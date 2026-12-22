import XCTest
@testable import DesktopPad

/// One pretend Mac: its own notes file, and a folder it shares with the others.
final class PretendMac {
    let store: DiskStore, book: NoteBook, sync: CloudSync, folder: SyncFolder
    var copies = 0
    init(_ name: String, in dir: URL, shared: String = "shared") throws {
        store = try DiskStore(folder: dir.appendingPathComponent(name)); book = NoteBook(store: store)
        folder = SyncFolder(root: dir.appendingPathComponent(shared), isCloud: false)
        sync = CloudSync(folder: folder, book: book, store: store, mac: name)
        sync.onArrival = { [unowned self] in copies += $0 }
    }
    /// Looks until there is nothing left to do.
    func look() {
        for _ in 0..<40 {
            if sync.status == .off { sync.start() } else { sync.look() }
            RunLoop.main.run(until: Date() + 0.03)
            while sync.isWorking { RunLoop.main.run(until: Date() + 0.005) }
            if case .done = sync.status { return }
        }
        XCTFail("never finished: \(sync.status)")
    }
    var texts: [String] { book.notes.values.filter { $0.deleted == nil }.map(\.body).sorted() }
    func id(_ start: String) -> String { book.notes.values.first { $0.body.hasPrefix(start) }?.id ?? "none" }
}

final class SyncTests: XCTestCase {
    var dir: URL!, a: PretendMac!, b: PretendMac!
    override func setUpWithError() throws {
        CloudSync.times = (0.05, 0.2, 0.15, 300)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("pad-unit-\(UUID().uuidString)")
        a = try PretendMac("aa", in: dir); b = try PretendMac("bb", in: dir)
    }
    override func tearDown() { a?.sync.stop(); b?.sync.stop(); a = nil; b = nil; try? FileManager.default.removeItem(at: dir) }
    var shared: URL { dir.appendingPathComponent("shared") }
    func files(_ part: String = "") -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: shared.appendingPathComponent(part).path)) ?? []).filter { $0.contains(".") }.sorted() }
    func settle() { for m in [a, b, a, b] { m!.look() } }
    /// Both must end with the same notes, and stay that way.
    func same(_ want: [String], file: StaticString = #filePath, line: UInt = #line) {
        settle()
        XCTAssertEqual(a.texts, want.sorted(), file: file, line: line); XCTAssertEqual(b.texts, want.sorted(), file: file, line: line)
        XCTAssertEqual(files().count, want.count, "\(files())", file: file, line: line)
        let shot = { (m: PretendMac) in m.book.notes.values.map { SyncedNote($0) }.sorted { $0.id < $1.id } }
        XCTAssertEqual(shot(a), shot(b), file: file, line: line)
        let before = files().map { (try? FileManager.default.attributesOfItem(atPath: shared.appendingPathComponent($0).path)[.modificationDate]) as? Date }
        settle()
        XCTAssertEqual(before, files().map { (try? FileManager.default.attributesOfItem(atPath: shared.appendingPathComponent($0).path)[.modificationDate]) as? Date }, "nothing is written again", file: file, line: line)
    }

    func testFileKeepsEverything() throws {
        for body in ["a", "", "\n\n a \n\n", "---\nid: x\n---\n", "çay ☕️ \u{0} nul", "a\r\nb\r\n", "| a |\n|---|\n| 1 |", "e\u{301} é"] {
            var n = SyncedNote(Note(id: UUID().uuidString, body: body, created: Date(timeIntervalSince1970: 1.2345), edited: Date(timeIntervalSince1970: 1_800_000_000.9996), position: -3.123456789012345e-7), versions: ["ab": 3, "hand": 1])
            n.pinned = true; n.archived = 5; n.archivedByPad = true; n.colour = .plum
            let back = try SyncedNote.read(n.file)
            XCTAssertEqual(back.note, n); XCTAssertEqual(Array(back.note.body.utf8), Array(body.utf8)); XCTAssertFalse(back.isByHand)
        }
        for junk in ["", "hello", "---\n", "---\ntitle: x\n---\nbody", "---\ndesktop-pad: 1\nid: ../../x\n---\n"] { XCTAssertThrowsError(try SyncedNote.read(junk)) }
        XCTAssertThrowsError(try SyncedNote.read("---\ndesktop-pad: 2\n---\n")) { XCTAssertEqual($0 as? SyncedNote.Unreadable, .newerVersion) }
    }
    func testFileNames() {
        let name = { (body: String) in SyncedNote(Note(id: "3F2A9C00-0000-0000-0000-000000000000", body: body, created: Date(), edited: Date(), position: 1)).fileName }
        XCTAssertEqual(name("## Trip to **Rome**\nx"), "Trip to Rome 3f2a9c.md"); XCTAssertEqual(name("../../etc/a:b"), "etc a b 3f2a9c.md".replacingOccurrences(of: "etc", with: name("../../etc/a:b").hasPrefix("etc") ? "etc" : ".. etc"))
        XCTAssertLessThan(name(String(repeating: "👨‍👩‍👧‍👦", count: 80)).utf8.count, 255); XCTAssertFalse(name(".hidden").hasPrefix("."))
    }
    func testNotesTravelBothWays() {
        let n = a.book.add("from a"); b.book.add("from b"); a.book.setPinned(n.id, true); a.book.setColour(n.id, .rose); a.book.setWindow(n.id, Placement(display: "", x: 1, top: 1, w: 1, h: 1))
        settle(); XCTAssertNil(b.book[n.id]?.window); XCTAssertEqual(b.book[n.id]?.colour, .rose); same(["from a", "from b"])
        b.book.edit(n.id, body: "from a\nmore"); same(["from a\nmore", "from b"]); XCTAssertNotNil(a.book[n.id]?.window)
        for i in 0..<30 { a.book.edit(n.id, body: "v\(i)"); a.look() } // Many versions while b is away.
        same(["v29", "from b"]); XCTAssertEqual(a.copies + b.copies, 0)
        XCTAssertTrue(files().contains { $0.hasPrefix("v29 ") }); XCTAssertFalse(files().contains { $0.hasPrefix("from a") })
    }
    func testBothEditedKeepsBoth() {
        let n = a.book.add("list"); settle()
        a.book.edit(n.id, body: "list A"); b.book.edit(n.id, body: "list B")
        same(["list A", "list B"]); XCTAssertEqual(a.copies + b.copies, 1)
    }
    func testDifferentChangesToOneNoteAreJoined() {
        let n = a.book.add("list"); settle()
        a.book.edit(n.id, body: "list A"); b.book.setPinned(n.id, true); b.book.setColour(n.id, .sky)
        same(["list A"]); XCTAssertEqual(a.book[n.id]?.pinned, true); XCTAssertEqual(a.book[n.id]?.colour, .sky)
    }
    func testDeleting() {
        let n = a.book.add("gone"), k = a.book.add("kept"); settle()
        a.book.delete(n.id); a.look(); b.look(); XCTAssertEqual(b.texts, ["gone", "kept"], "Undo is still possible"); a.book.purge(n.id)
        same(["kept"]); XCTAssertEqual(files("deleted").count, 1)
        // Deleted here, but someone went on writing on the other Mac.
        b.book.edit(k.id, body: "kept, and longer"); a.book.delete(k.id); a.book.purge(k.id)
        same(["kept, and longer"])
    }
    func testAThrownAwayFileOrFolderComesBack() throws {
        a.book.add("one"); a.book.add("two"); settle()
        try FileManager.default.removeItem(at: shared.appendingPathComponent(files()[0])); same(["one", "two"])
        try FileManager.default.removeItem(at: shared); same(["one", "two"])
    }
    func testEmptyOrDamagedFilesNeverReplaceText() throws {
        a.book.add("precious"); settle(); let file = shared.appendingPathComponent(files()[0])
        try Data().write(to: file); settle(); XCTAssertEqual(a.texts, ["precious"]); XCTAssertEqual(b.texts, ["precious"])
        try FileManager.default.removeItem(at: file); same(["precious"])
        let again = shared.appendingPathComponent(files()[0]), text = try String(contentsOf: again, encoding: .utf8)
        try text.replacingOccurrences(of: "precious", with: "").write(to: again, atomically: true, encoding: .utf8); same(["precious"])
        try "my own file".write(to: shared.appendingPathComponent("mine.md"), atomically: true, encoding: .utf8); settle()
        XCTAssertEqual(try String(contentsOf: shared.appendingPathComponent("mine.md"), encoding: .utf8), "my own file")
    }
    func testEditingAFileByHand() throws {
        a.book.add("milk"); settle()
        for text in ["milk and eggs", "milk and more"] {
            let file = shared.appendingPathComponent(files()[0]), old = try String(contentsOf: file, encoding: .utf8), body = a.texts[0]
            try old.replacingOccurrences(of: "---\n\(body)\n", with: "---\n\(text)\n").write(to: file, atomically: true, encoding: .utf8); same([text])
        }
        let own = shared.appendingPathComponent("shopping.md"); try FileManager.default.moveItem(at: shared.appendingPathComponent(files()[0]), to: own); same(["milk and more"])
        a.book.edit(a.id("milk"), body: "bread"); same(["bread"]); XCTAssertEqual(files(), ["shopping.md"], "a name you chose stays")
    }
    /// iCloud keeps one of two files and sets the other aside.
    func testVersionsThatICloudSetAside() throws {
        let n = a.book.add("x"); settle(); a.book.edit(n.id, body: "x from a"); a.look()
        let before = files()[0], kept = try String(contentsOf: shared.appendingPathComponent(before), encoding: .utf8)
        var other = try SyncedNote.read(kept).note; other.body = "x from b"; other.versions = ["aa": 1, "bb": 1]
        for m in [a!, b!] { var open = true; m.folder.otherVersions = { _ in open ? [other.file] : [] }; m.folder.settleVersions = { _ in open = false } }
        same(["x from a", "x from b"])
    }
    func testTwoFilesForOneNote() throws {
        let n = a.book.add("twin"); settle(); let one = files()[0], text = try String(contentsOf: shared.appendingPathComponent(one), encoding: .utf8)
        try text.write(to: shared.appendingPathComponent("twin 2.md"), atomically: true, encoding: .utf8); same(["twin"]); XCTAssertNotNil(a.book[n.id])
        var other = try SyncedNote.read(text).note; other.body = "twin, other"; other.versions = ["cc": 1]
        try other.file.write(to: shared.appendingPathComponent("twin 3.md"), atomically: true, encoding: .utf8); same(["twin", "twin, other"])
    }
    func testTidyingRespectsTheOtherMac() {
        let old = Date(timeIntervalSinceNow: -20 * 86_400); a.book.now = { old }
        let n = a.book.add("in use"); let w = a.book.add("own window"); a.book.now = Date.init; settle()
        b.book.edit(n.id, body: "in use, today"); b.look()
        a.book.setWindow(w.id, Placement(display: "", x: 1, top: 1, w: 1, h: 1)); a.look()
        _ = a.book.tidy(after: 14); same(["in use, today", "own window"]); XCTAssertNil(b.book[n.id]?.archived)
        b.book.archive(n.id); same(["in use, today", "own window"]); XCTAssertNotNil(a.book[n.id]?.archived)
    }
    func testImages() throws {
        let name = "\(UUID().uuidString).png", data = Data([1, 2, 3]); try data.write(to: a.store.imageFolder.appendingPathComponent(name))
        let n = a.book.add("pic\n![](images/\(name))"); settle()
        XCTAssertEqual(try Data(contentsOf: b.store.imageFolder.appendingPathComponent(name)), data)
        a.book.delete(n.id); a.book.purge(n.id); same([]); XCTAssertEqual(files("images"), [])
    }
    func testOffAndOnAgain() {
        let n = a.book.add("one"), gone = a.book.add("two"); settle(); a.sync.stop()
        a.book.edit(n.id, body: "one, offline"); a.book.delete(gone.id); a.book.purge(gone.id); b.book.add("three"); b.look(); XCTAssertEqual(b.texts, ["one", "three", "two"])
        same(["one, offline", "three"])
    }
    func testUnreadableFolderChangesNothing() throws {
        a.book.add("safe"); settle(); try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: shared.path)
        a.sync.look(); while a.sync.isWorking { RunLoop.main.run(until: Date() + 0.005) }
        XCTAssertEqual(a.texts, ["safe"]); if case .problem = a.sync.status {} else { XCTFail("\(a.sync.status)") }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shared.path); same(["safe"])
    }
    /// Many random changes on three Macs, some of them away for a while. Every text written must still be somewhere, or have been replaced by its own next version.
    func testRandomChangesNeverLoseText() throws {
        for seed in 1...6 {
            var r = Seeded(state: UInt64(seed)); let root = dir.appendingPathComponent("r\(seed)")
            let macs = try ["aa", "bb", "cc"].map { try PretendMac($0, in: root) }
            var n = 0
            for _ in 0..<60 {
                let m = macs.randomElement(using: &r)!, notes = m.book.notes.values.sorted { $0.id < $1.id }
                switch Int.random(in: 0..<10, using: &r) {
                case 0, 1: n += 1; m.book.add("<\(n)>")
                case 2...5: if let x = notes.randomElement(using: &r) { n += 1; m.book.edit(x.id, body: x.body + "<\(n)>") } // Text is only ever added.
                case 6: if let x = notes.randomElement(using: &r) { m.book.setPinned(x.id, !x.pinned) }
                case 7: if let x = notes.randomElement(using: &r) { x.archived == nil ? m.book.archive(x.id) : m.book.restore(x.id) }
                default: m.look()
                }
            }
            for _ in 0..<3 { macs.forEach { $0.look() } }
            let all = macs.map { Set($0.texts) }
            XCTAssertEqual(all[0], all[1], "seed \(seed)"); XCTAssertEqual(all[1], all[2], "seed \(seed)")
            let joined = all[0].joined(separator: "\n")
            XCTAssertEqual((1...n).filter { !joined.contains("<\($0)>") }, [], "lost with seed \(seed)")
            macs.forEach { $0.sync.stop() }
        }
    }
    func testManyNotes() throws {
        let log = { (what: String, m: PretendMac, t: Date) in print("\(what): \(String(format: "%.1f s, reading %.2f, on the main queue %.3f", -t.timeIntervalSinceNow, m.sync.readTime, m.sync.decisionTime))") }
        for i in 0..<5000 { a.book.add("Note number \(i)\n- [ ] something") }
        let once = { (m: PretendMac) in if m.sync.status == .off { m.sync.start() } else { m.sync.look() }; while m.sync.isWorking { RunLoop.main.run(until: Date() + 0.001) } }
        var t = Date(); once(a); log("5,000 notes written", a, t); a.look()
        t = Date(); once(b); log("5,000 notes read", b, t); b.look(); XCTAssertEqual(b.texts.count, 5000)
        t = Date(); once(b); log("nothing new among 5,000", b, t); XCTAssertLessThan(b.sync.decisionTime, 0.25)
    }
}
struct Seeded: RandomNumberGenerator { var state: UInt64; mutating func next() -> UInt64 { state &+= 0x9e3779b97f4a7c15; var z = state; z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9; z = (z ^ (z >> 27)) &* 0x94d049bb133111eb; return z ^ (z >> 31) } }
