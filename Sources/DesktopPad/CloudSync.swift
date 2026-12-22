import CoreServices
import CryptoKit
import Foundation
import IOKit

/// What a note looked like when it was last the same here and in the shared folder.
struct SyncBase { var name: String, note: SyncedNote }

/// Keeps the notes on this Mac and the shared folder the same. Notes always live on this Mac as well, so it works offline.
/// Decisions are made on the main queue, next to the notes. Files are only touched in the background.
final class CloudSync {
    enum Status: Equatable {
        case off, working, waiting(Int), done(Date), problem(String)
        var text: String {
            switch self {
            case .off: return "Off"
            case .working: return "Syncing…"
            case .waiting(let n): return n == 1 ? "Waiting for iCloud: 1 item" : "Waiting for iCloud: \(n) items"
            case .done(let date): return "Up to date at \(date.formatted(date: .omitted, time: .shortened))"
            case .problem(let text): return text
            }
        }
    }
    /// Seconds: after a change, at most while typing, before a missing file is written again, and between regular looks.
    static var times = (quiet: 2.0, most: 10.0, missing: 20.0, look: 300.0)

    private(set) var status = Status.off { didSet { if status != oldValue { onStatus?(status) } } }
    var onStatus: ((Status) -> Void)?
    /// Called after notes changed because of another Mac, with the number of notes kept twice.
    var onArrival: ((_ copies: Int) -> Void)?
    /// Notes that cannot be changed right now, for example in the middle of composing a character.
    var isBusy: (String) -> Bool = { _ in false }

    var isWorking: Bool { isRunning }
    let folder: SyncFolder
    private let book: NoteBook, store: DiskStore, mac: String
    private let queue = DispatchQueue(label: "pad.sync", qos: .utility)
    private var bases: [String: SyncBase] = [:]
    private var isOn = false, isRunning = false, again = false, isDirty = false
    /// Goes up when sync is stopped, so that a pass still under way stops too.
    private var round = 0
    private var firstChange: Date?, timer: Timer?, lookTimer: Timer?
    private var missing: [String: Date] = [:]
    private var stream: FSEventStreamRef?
    /// How long the last pass held up the main queue.
    private(set) var decisionTime = 0.0, readTime = 0.0

    init(folder: SyncFolder, book: NoteBook, store: DiskStore, mac: String = CloudSync.thisMac) {
        self.folder = folder; self.book = book; self.store = store; self.mac = mac
    }
    deinit { stopWatching() }

    /// A short code for this Mac. It comes from the hardware, so a copy of the notes on a new Mac gets its own.
    static let thisMac: String = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(service) }
        let id = IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String ?? UUID().uuidString
        return SHA256.hash(data: Data("desktop pad \(id)".utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }()

    // MARK: On and off

    func start() {
        guard !isOn else { return }
        isOn = true; status = .working
        bases = store.loadBases()
        book.onChange = { [weak self] in self?.noteChanged() }
        look()
    }

    /// Notes stay on this Mac and in the folder. Turning it on later continues where it stopped.
    func stop() {
        isOn = false; round += 1; isRunning = false; again = false
        book.onChange = nil
        timer?.invalidate(); lookTimer?.invalidate(); firstChange = nil
        stopWatching()
        status = .off
    }

    /// Hands over the last changes before the app quits, without holding it up for long.
    func finish() {
        guard isOn, isDirty else { return }
        round += 1
        let ready = DispatchSemaphore(value: 0); var found: SyncFolder.Snapshot?
        queue.async { [folder] in found = try? folder.snapshot(); ready.signal() }
        guard ready.wait(timeout: .now() + 1.5) == .success, let found else { return }
        let plan = decide(found), old = bases, done = DispatchSemaphore(value: 0)
        var results: [(String, SyncBase?)] = []
        queue.async { [folder, images = store.imageFolder, used = book.imagesInUse] in
            _ = try? folder.exchangeImages(used, with: images)
            results = Self.carryOut(plan, folder: folder, old: old).results; done.signal()
        }
        if done.wait(timeout: .now() + 1.5) == .success { keep(results) }
    }

    private func noteChanged() {
        isDirty = true
        let first = firstChange ?? Date(); firstChange = first
        schedule(max(0.05, min(Self.times.quiet, first.addingTimeInterval(Self.times.most).timeIntervalSinceNow)))
    }
    private func schedule(_ delay: Double) {
        timer?.invalidate()
        timer = .scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in self?.look() }
    }

    // MARK: One pass: read, decide, write

    func look() {
        guard isOn else { return }
        guard !isRunning else { again = true; return }
        isRunning = true; again = false; isDirty = false; firstChange = nil
        timer?.invalidate(); lookTimer?.invalidate()
        let round = round
        queue.async { [weak self, folder] in
            let start = Date(), found = Result { try folder.snapshot() }, time = -start.timeIntervalSinceNow
            DispatchQueue.main.async {
                guard let self, self.isOn, self.round == round else { return }
                self.readTime = time
                switch found {
                case .failure(let e): self.end(problem: e)
                case .success(let snapshot):
                    self.watch()
                    self.act(on: snapshot, round)
                }
            }
        }
    }

    private func act(on snapshot: SyncFolder.Snapshot, _ round: Int) {
        let start = Date(), plan = decide(snapshot); decisionTime = -start.timeIntervalSinceNow
        let old = bases, images = store.imageFolder, used = book.imagesInUse
        if plan.changedNotes { onArrival?(plan.copies) }
        queue.async { [weak self, folder] in
            // Images go first, so that a note never arrives without them.
            let pictures = Result { try folder.exchangeImages(used, with: images) }
            let done = Self.carryOut(plan, folder: folder, old: old)
            DispatchQueue.main.async {
                guard let self else { return }
                self.keep(done.results)
                guard self.isOn, self.round == round else { return }
                if case .success(let p) = pictures, p.arrived { self.onArrival?(0) }
                // Images nobody uses any more leave the folder. Another Mac that still needs one puts it back.
                let unused = done.dropped.subtracting(self.book.imagesInUse)
                if !unused.isEmpty { self.queue.async { folder.removeImages(unused) } }
                if let e = done.problem { return self.end(problem: e) }
                if case .failure(let e) = pictures { return self.end(problem: e) }
                let imagesLeft = (try? pictures.get().waiting) ?? 0
                self.end(waiting: snapshot.waiting.count + snapshot.uploading + imagesLeft + plan.missing + plan.held, wrote: !plan.jobs.isEmpty, newer: snapshot.hasNewerFormat)
            }
        }
    }

    private func end(problem: Error? = nil, waiting: Int = 0, wrote: Bool = false, newer: Bool = false) {
        isRunning = false
        var next = Self.times.look
        switch problem as? SyncFolder.Problem {
        case .changedMeanwhile?: again = true
        case .off?: status = .problem("iCloud Drive is turned off on this Mac"); next = 30
        case .notAllowed?: status = .problem("Allow iCloud Drive in System Settings to sync"); next = 30
        case .other(let text)?: status = .problem("iCloud: \(text)"); next = 30
        case nil:
            if let problem { status = .problem("iCloud: \(problem.localizedDescription)"); next = 30 } else if newer { status = .problem("Some notes come from a newer version of this app. Update it here too.") } else if waiting > 0 || wrote {
                // Written files count as waiting until the next look has seen them uploaded.
                status = waiting > 0 ? .waiting(waiting) : .working
                next = wrote ? Self.times.quiet : min(5, Self.times.missing / 2)
            } else { status = .done(Date()) }
        }
        if again { schedule(0.3) } else if isDirty { noteChanged() } else {
            lookTimer = .scheduledTimer(withTimeInterval: next, repeats: false) { [weak self] _ in self?.look() }
        }
    }

    private func keep(_ results: [(String, SyncBase?)]) {
        for (id, base) in results { setBase(id, base) }
    }
    private func setBase(_ id: String, _ base: SyncBase?) {
        if let base, let old = bases[id], old.name == base.name, old.note == base.note { return }
        if base == nil, bases[id] == nil { return }
        bases[id] = base
        store.saveBase(id, base)
    }

    struct Plan { var jobs: [SyncFolder.Job] = [], changedNotes = false, copies = 0, missing = 0, held = 0 }

    /// Compares every note three ways: here, in the folder, and as both were the last time.
    /// Changes the notes on this Mac at once, and returns what to write.
    func decide(_ found: SyncFolder.Snapshot) -> Plan {
        var plan = Plan(), copies: [SyncedNote] = []
        let now = Date()
        for id in Set(book.notes.keys).union(bases.keys).union(found.files.keys) {
            let base = bases[id], files = found.files[id] ?? [], gone = found.deleted[id]
            if let name = base?.name, found.waiting.contains(name) { continue }
            let local = book[id]
            if let local, local.deleted != nil { continue } // Undo is still possible.
            // Nearly always nothing happened.
            if let local, let base, gone == nil, files.count == 1, let f = files.first, !f.isByHand, !f.hasOtherVersions, f.name == base.name, f.note == base.note,
               SyncedNote(local, versions: base.note.versions) == base.note { missing[id] = nil; continue }
            if isBusy(id) { plan.held += 1; continue }

            guard let local else {
                if files.isEmpty {
                    if let base { if gone == nil { plan.jobs.append(.delete(id: id, versions: base.note.versions, seen: [])) } else { setBase(id, nil) } }
                    continue
                }
                let newest = files.dropFirst().reduce(files[0].note.versions) { $0.joined($1.note.versions) }
                // Deleted here or on another Mac, unless someone went on writing.
                if let end = gone ?? base?.note.versions, end.includes(newest) { plan.jobs.append(.delete(id: id, versions: end, seen: files)); continue }
                if files.allSatisfy({ $0.note.body.allSatisfy(\.isWhitespace) }) { continue }
                var note = files[0].note
                for f in files.dropFirst() { note = join(note, f.note, base: nil, isLocal: false, &copies) }
                if gone != nil { plan.jobs.append(.undelete(id: id)) }
                receive(note, files: files, base: nil, &plan)
                continue
            }

            // An empty note stays on this Mac until something is written in it.
            guard local.hasContent else { continue }
            let versions = base?.note.versions ?? [:], ours = SyncedNote(local, versions: versions)
            let isNew = base.map { $0.note.body != ours.body } ?? true
            if let gone {
                if !isNew, gone.includes(versions), files.allSatisfy({ gone.includes($0.note.versions) }) {
                    book.forget(id); plan.changedNotes = true
                    if files.isEmpty { setBase(id, nil) } else { plan.jobs.append(.delete(id: id, versions: gone, seen: files)) }
                    continue
                }
                plan.jobs.append(.undelete(id: id))
            }
            if files.isEmpty {
                if base != nil, gone == nil {
                    // A renamed or slow file may still turn up. A file that was only thrown away comes back, because the note was not deleted.
                    let since = missing[id] ?? now; missing[id] = since
                    if now.timeIntervalSince(since) < Self.times.missing { plan.missing += 1; continue }
                }
                missing[id] = nil
                var note = ours
                if isNew || gone != nil { note.versions = (gone ?? [:]).joined(versions); note.versions[mac, default: 0] += 1 }
                plan.jobs.append(.write(note, name: nil, seen: []))
                continue
            }
            missing[id] = nil
            // A file without any text never replaces a note that has some.
            let written = files.filter { !$0.note.body.allSatisfy(\.isWhitespace) }
            var note = ours, isLocal = true
            for f in written { note = join(note, f.note, base: isLocal ? base?.note : nil, isLocal: isLocal, &copies); isLocal = false }
            if written.isEmpty { note.versions = files.reduce(versions) { $0.joined($1.note.versions) }; note.versions[mac, default: 0] += 1 }
            // A note in its own window is in use, whatever another Mac thinks.
            if note.archivedByPad, local.archived == nil, local.window != nil { note.archived = nil; note.archivedByPad = false; note.edited = SyncedNote.ms(now) }
            receive(note, files: files, base: base, &plan)
        }
        for c in copies where book[c.id] == nil && bases[c.id] == nil && found.deleted[c.id] == nil && found.files[c.id] == nil {
            book.receive(c); plan.changedNotes = true; plan.copies += 1
            plan.jobs.append(.write(c, name: nil, seen: []))
        }
        return plan
    }

    private func join(_ a: SyncedNote, _ b: SyncedNote, base: SyncedNote?, isLocal: Bool, _ copies: inout [SyncedNote]) -> SyncedNote {
        // Two files are compared as they are: neither is being written in right now.
        let r = SyncedNote.merge(ours: a, theirs: b, base: isLocal ? base : a, mac: mac)
        if let c = r.copy, !copies.contains(where: { $0.id == c.id }) { copies.append(c) }
        return r.note
    }

    private func receive(_ note: SyncedNote, files: [SyncFolder.File], base: SyncBase?, _ plan: inout Plan) {
        if book.receive(note) { plan.changedNotes = true }
        let first = files[0]
        if files.count == 1, first.note == note, !first.isByHand { return setBase(note.id, SyncBase(name: first.name, note: note)) }
        // Keep a name you gave the file yourself; follow the title otherwise.
        let isOwnName = first.name != first.note.fileName && first.name != base?.note.fileName
        plan.jobs.append(.write(note, name: isOwnName ? first.name : nil, seen: files))
    }

    private static func carryOut(_ plan: Plan, folder: SyncFolder, old: [String: SyncBase]) -> (results: [(String, SyncBase?)], dropped: Set<String>, problem: Error?) {
        var results: [(String, SyncBase?)] = [], dropped = Set<String>(), problem: Error?
        for job in plan.jobs {
            do {
                let name = try folder.run(job)
                switch job {
                case .write(let note, _, _):
                    if let before = old[note.id]?.note.body, before != note.body { dropped.formUnion(Markdown.images(in: before)) }
                    results.append((note.id, SyncBase(name: name!, note: note)))
                case .delete(let id, _, let seen):
                    for body in [old[id]?.note.body].compactMap({ $0 }) + seen.map(\.note.body) { dropped.formUnion(Markdown.images(in: body)) }
                    results.append((id, nil))
                case .undelete: break
                }
            } catch SyncFolder.Problem.changedMeanwhile { problem = problem ?? SyncFolder.Problem.changedMeanwhile } catch { problem = error; break }
        }
        return (results, dropped, problem)
    }

    // MARK: Watching

    private func watch() {
        guard stream == nil else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let run: FSEventStreamCallback = { _, info, _, _, _, _ in Unmanaged<CloudSync>.fromOpaque(info!).takeUnretainedValue().folderChanged() }
        guard let s = FSEventStreamCreate(nil, run, &context, [folder.root.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
    }
    private func folderChanged() { if isOn { if isRunning { again = true } else if firstChange == nil { schedule(0.3) } } }
    private func stopWatching() {
        guard let s = stream else { return }
        FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s); stream = nil
    }
}
