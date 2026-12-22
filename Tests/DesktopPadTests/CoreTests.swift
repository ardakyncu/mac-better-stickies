import XCTest
@testable import DesktopPad

final class MemoryStore: NoteStore {
    var saved: [String: Note] = [:], purged: [String] = []
    func loadAll() -> [Note] { Array(saved.values) }
    func save(_ note: Note) { saved[note.id] = note }
    func purge(_ id: String) { saved[id] = nil; purged.append(id) }
}

final class MarkdownTests: XCTestCase {
    func testSplitAndJoinKeepEveryCharacter() {
        let id = UUID().uuidString
        for body in ["", "a", "a\n", "\n\na", "a\n```sh\nls | wc\n- [ ] no\n```\nb", "```\nx\n```", "a\n\n```\n\n\ny\n```\n", "```\nunclosed", "```\na\n```\n\n```\nb\n```",
                     "x\n![alt](images/\(id).png)\ny", "````\n```\ninner\n```\n````", "text with ``` inside", "```not a fence at all\nx\n```"] {
            XCTAssertEqual(Markdown.join(Markdown.split(body)), body)
        }
        XCTAssertEqual(Markdown.split("a\n```sh\nls\n```\nb"), [.text("a"), .code(language: "sh", "ls"), .text("b")])
    }
    func testCodeContainingAFenceStaysOneBlock() {
        let s: [Segment] = [.code(language: "md", "```\nhi\n```"), .text("after")]
        XCTAssertEqual(Markdown.split(Markdown.join(s)), s)
    }
    func testForeignImagePathsStayText() {
        for p in ["../../secret.png", "https://x.com/a.png", "images/../a.png", "/etc/passwd"] { XCTAssertEqual(Markdown.split("![a](\(p))"), [.text("![a](\(p))")]) }
    }
    func testPrefixes() {
        XCTAssertEqual(Markdown.prefix(of: "- [x] done")?.kind, .check(true))
        XCTAssertEqual(Markdown.prefix(of: "  - [ ] sub")?.depth, 1)
        XCTAssertEqual(Markdown.prefix(of: "- [ ]")?.length, 5)
        XCTAssertEqual(Markdown.prefix(of: "* a")?.kind, .bullet)
        XCTAssertEqual(Markdown.prefix(of: "9. a")?.next, "10. ")
        XCTAssertEqual(Markdown.prefix(of: "> q")?.kind, .quote)
        XCTAssertNil(Markdown.prefix(of: "-5 degrees")); XCTAssertNil(Markdown.prefix(of: "14:00 dentist"))
    }
    func testTidyChecks() {
        XCTAssertEqual(Markdown.tidyChecks("[] a\n[x] b\n* [ ] c\nsee [1] d"), "- [ ] a\n- [x] b\n- [ ] c\nsee [1] d")
    }
    func testSpans() {
        func kinds(_ s: String) -> [String] { Markdown.spans(s).map { "\($0.kind):" + (s as NSString).substring(with: $0.content) } }
        XCTAssertEqual(kinds("**14:00** and *it*"), ["bold:14:00", "italic:it"])
        XCTAssertEqual(kinds("snake_case_name 2*3*4 a * b * c"), [])
        XCTAssertEqual(kinds("`**raw**`"), ["code:**raw**"])
        XCTAssertEqual(kinds("[site](https://a.co/x_(y))"), ["link(\"https://a.co/x_(y)\"):site"])
        XCTAssertEqual(kinds("go https://a.co/b_c_d."), ["link(\"https://a.co/b_c_d\"):https://a.co/b_c_d"])
        XCTAssertEqual(kinds("~~old~~"), ["strike:old"])
        XCTAssertEqual(Set(kinds("**a *b* c**")), ["bold:a *b* c", "italic:b"])
    }
    func testOnlyWebAndMailLinksOpen() {
        XCTAssertNotNil(Markdown.safeURL("https://a.co")); XCTAssertNotNil(Markdown.safeURL("mailto:a@b.co"))
        for bad in ["file:///etc/passwd", "javascript:alert(1)", "smb://x", "x-apple.systempreferences:a", "a.co"] { XCTAssertNil(Markdown.safeURL(bad)) }
    }
    func testTitleAndProgress() {
        let n = { Note(id: "1", body: $0, created: Date(), edited: Date(), position: 1) }
        XCTAssertEqual(n("\n## **Trip** to `Rome`\nx").title, "Trip to Rome")
        XCTAssertEqual(n("```\nls -l\n```").title, "ls -l")
        XCTAssertEqual(n("- [x] a\n- [ ] b\n```\n- [ ] c\n```").progress?.total, 2)
        XCTAssertNil(n("a").progress)
    }
}

final class NoteBookTests: XCTestCase {
    var store = MemoryStore(), book: NoteBook!, clock = Date(timeIntervalSince1970: 1_800_000_000)
    override func setUp() { store = MemoryStore(); book = NoteBook(store: store); book.now = { [unowned self] in clock } }
    func bodies(_ l: [Note]) -> [String] { l.map(\.body) }

    func testOrderPinAndMove() {
        let a = book.add("a"), b = book.add("b"), c = book.add("c")
        XCTAssertEqual(bodies(book.onPad), ["c", "b", "a"])
        book.setPinned(a.id, true); XCTAssertEqual(bodies(book.onPad), ["a", "c", "b"])
        book.setPinned(a.id, false)
        book.move(c.id, to: 2); XCTAssertEqual(bodies(book.onPad), ["b", "a", "c"])
        book.move(c.id, to: 1); XCTAssertEqual(bodies(book.onPad), ["b", "c", "a"])
        book.move(a.id, to: 0); XCTAssertEqual(bodies(book.onPad), ["a", "b", "c"])
        for i in 0..<200 { book.move(i % 2 == 0 ? b.id : c.id, to: 1) } // runs out of decimals unless renumbered
        book.move(c.id, to: 1); XCTAssertEqual(bodies(book.onPad), ["a", "c", "b"])
    }
    func testNewNoteWaitsOnTopAndIsSavedOnlyOnceWritten() {
        let other = book.add("other"); book.setPinned(other.id, true)
        book.newDraft(); let first = book.draft
        XCTAssertNil(store.saved[first]); XCTAssertEqual(book.onPad.map(\.id), [other.id])
        book.edit(first, body: "hello"); XCTAssertEqual(store.saved[first]?.body, "hello") // Safe while it is still being written.
        let later = book.add("later")
        book.newDraft()
        XCTAssertEqual(book.onPad.map(\.id), [other.id, first, later.id]); XCTAssertNotEqual(book.draft, first)
        for nothing in ["", "- [ ] ", "- [ ] \n- \n", "```\n\n```"] {
            let id = book.draft
            book.edit(id, body: nothing); book.newDraft()
            XCTAssertNil(book[id], nothing); XCTAssertNil(store.saved[id], nothing)
        }
        clock += 20 * 86_400
        XCTAssertFalse(book.tidy(after: 14).contains { $0.id == book.draft })
    }
    func testSearch() {
        book.add("Router at 192.168.1.1"); book.add("Café Çeşme, IŞIK sokak"); let p = book.add("Parking level 3"); book.archive(p.id)
        XCTAssertEqual(bodies(book.search("ROUTER")), ["Router at 192.168.1.1"])
        for q in ["cafe", "çeşme", "cesme", "ışık", "isik", "IŞIK", "sokak cafe"] { XCTAssertEqual(book.search(q).count, 1, q) }
        XCTAssertEqual(book.search("level park").first?.id, p.id)
        XCTAssertEqual(book.search("router parking").count, 0)
        XCTAssertEqual(book.search("  ").count, 2)
        XCTAssertEqual(book.search("r").last?.id, p.id, "archived notes come last")
    }
    func testTidy() {
        let old = book.add("old"), pin = book.add("pin"), out = book.add("out"), open = book.add("open")
        book.setPinned(pin.id, true); book.setWindow(out.id, Placement(display: "d", x: 0, top: 0, w: 1, h: 1))
        clock += 13 * 86_400; XCTAssertTrue(book.tidy(after: 14).isEmpty)
        let new = book.add("new"); clock += 2 * 86_400
        XCTAssertTrue(book.tidy(after: 0).isEmpty, "off")
        let moved = book.tidy(after: 14, except: [open.id])
        XCTAssertEqual(moved.map(\.id), [old.id])
        XCTAssertEqual(book[old.id]?.archivedByPad, true); XCTAssertNil(book[new.id]?.archived)
        book.putBack(moved, touch: true); XCTAssertTrue(book.tidy(after: 14, except: [open.id]).isEmpty, "undo must stick")
        book.setPinned(pin.id, false); book.setWindow(out.id, nil)
        XCTAssertTrue(book.tidy(after: 14, except: [open.id]).isEmpty, "unpinning must not archive at once")
    }
    func testDeleteUndoPurge() {
        let a = book.add("a"); book.delete(a.id)
        XCTAssertTrue(book.onPad.isEmpty); XCTAssertTrue(book.search("a").isEmpty); XCTAssertNotNil(store.saved[a.id])
        book.putBack([a]); XCTAssertEqual(book.onPad.count, 1)
        book.purge(a.id); XCTAssertEqual(book.onPad.count, 1, "a note that is not deleted cannot be purged")
        book.delete(a.id); book.purge(a.id); XCTAssertNil(store.saved[a.id])
        let b = book.add("b"); book.delete(b.id)
        XCTAssertTrue(NoteBook(store: store).notes.isEmpty); XCTAssertEqual(store.purged.last, b.id)
    }
    func testSearchSpeedWith5000Notes() {
        for i in 0..<5000 { book.add("Note \(i) " + String(repeating: "some ordinary words about errands and çay ", count: 12)) }
        let t = Date(); for q in ["n", "no", "not", "note 49", "note 4999", "cay errands", "zzz"] { _ = book.search(q) }
        let ms = Date().timeIntervalSince(t) / 7 * 1000
        print("average search, 5,000 notes: \(ms) ms"); XCTAssertLessThan(ms, 100)
    }
}

final class DiskStoreTests: XCTestCase {
    var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("pad-test-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testEverythingSurvivesReopening() throws {
        var store: DiskStore? = try DiskStore(folder: dir)
        var n = Note(id: UUID().uuidString, body: "çay ☕️ 'q' \"q\" \u{0} nul\nline", created: Date(timeIntervalSince1970: 1), edited: Date(timeIntervalSince1970: 2.5), position: 3.25)
        n.pinned = true; n.archived = Date(timeIntervalSince1970: 9); n.archivedByPad = true
        n.window = Placement(display: "D", x: 1, top: 2, w: 3, h: 4, collapsed: true)
        let empty = Note(id: "e", body: "", created: n.created, edited: n.edited, position: 1)
        store!.save(n); store!.save(empty); store!.flush(); store = nil
        XCTAssertEqual(try DiskStore(folder: dir).loadAll().sorted { $0.id < $1.id }, [n, empty].sorted { $0.id < $1.id })
    }
    func testDamagedFileIsKeptNotOverwritten() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let junk = Data(repeating: 65, count: 9000); try junk.write(to: dir.appendingPathComponent("notes.db"))
        let store = try DiskStore(folder: dir)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.recovered)), junk); XCTAssertEqual(store.loadAll(), [])
    }
    func testNewerFileIsRefusedAndUntouched() throws {
        _ = try DiskStore(folder: dir)
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3"); p.arguments = [dir.appendingPathComponent("notes.db").path, "PRAGMA user_version = 99"]; try p.run(); p.waitUntilExit()
        XCTAssertThrowsError(try DiskStore(folder: dir)); XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: dir.path).contains { $0.contains("damaged") })
    }
    func testSaveFailureIsReportedAndRetried() throws {
        let store = try DiskStore(folder: dir)
        let bad = expectation(description: "reported"), good = expectation(description: "recovered"); bad.assertForOverFulfill = false
        store.onSaveProblem = { $0 == nil ? good.fulfill() : bad.fulfill() }
        // Another process holds the file for four seconds.
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", "(echo 'BEGIN IMMEDIATE;'; sleep 4; echo 'COMMIT;') | /usr/bin/sqlite3 '\(dir.appendingPathComponent("notes.db").path)'"]; try p.run()
        Thread.sleep(forTimeInterval: 0.5)
        store.save(Note(id: "x", body: "kept", created: Date(), edited: Date(), position: 1))
        wait(for: [bad, good], timeout: 15); p.waitUntilExit()
        XCTAssertEqual(store.loadAll().first?.body, "kept")
    }
    func testOldPadTextAndImages() throws {
        let store = try DiskStore(folder: dir)
        try "hello\n".write(to: dir.appendingPathComponent("pad.txt"), atomically: true, encoding: .utf8)
        XCTAssertEqual(store.takeOldPadText(), "hello\n"); store.finishOldPadText()
        XCTAssertNil(store.takeOldPadText()); XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("pad-imported.txt").path))
        let a = "\(UUID().uuidString).png", b = "\(UUID().uuidString).png"
        for n in [a, b, "mine.png"] { try Data([1]).write(to: store.imageFolder.appendingPathComponent(n)) }
        store.removeUnusedImages(keeping: [a])
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: store.imageFolder.path)), [a, "mine.png"])
    }
}
