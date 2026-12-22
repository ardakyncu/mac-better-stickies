import Foundation
import SQLite3

protocol NoteStore: AnyObject {
    func loadAll() -> [Note]
    func save(_ note: Note)
    func purge(_ id: String)
}

/// Keeps notes in one SQLite file. Writes happen in the background straight after each change;
/// if typing outpaces the disk, only the newest version of a note is written.
final class DiskStore: NoteStore {
    enum Problem: Error { case newerVersion, unusable(String) }
    static let version: Int32 = 2

    let folder: URL
    var imageFolder: URL { folder.appendingPathComponent("images", isDirectory: true) }
    /// Called on the main queue with a message when saving fails, and with nil once it works again.
    var onSaveProblem: ((String?) -> Void)?
    /// Set when a damaged file was moved aside on opening.
    private(set) var recovered: URL?

    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "pad.store", qos: .userInitiated)
    private let lock = NSLock()
    private var pending: [String: Note?] = [:], pendingBases: [String: SyncBase?] = [:]
    private var failing = false

    init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("images"), withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("notes.db")
        do { try open(file) } catch Problem.newerVersion { throw Problem.newerVersion } catch {
            // Never write over notes we could not read: move the file aside first.
            sqlite3_close(db); db = nil
            let aside = folder.appendingPathComponent("notes-damaged-\(Int(Date().timeIntervalSince1970)).db")
            guard FileManager.default.fileExists(atPath: file.path) else { throw error }
            for ending in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: file.path + ending) {
                try FileManager.default.moveItem(atPath: file.path + ending, toPath: aside.path + ending)
            }
            recovered = aside
            try open(file)
        }
    }

    deinit { sqlite3_close(db) }

    private func open(_ file: URL) throws {
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { throw problem() }
        sqlite3_busy_timeout(db, 2000)
        guard try text("PRAGMA quick_check") == "ok" else { throw Problem.unusable("The notes file is damaged.") }
        let found = Int32(try text("PRAGMA user_version")) ?? 0
        if found > Self.version { sqlite3_close(db); db = nil; throw Problem.newerVersion }
        try run("PRAGMA journal_mode = WAL")
        try run("PRAGMA synchronous = FULL")
        try run("""
            CREATE TABLE IF NOT EXISTS notes (
              id TEXT PRIMARY KEY, body TEXT NOT NULL, created REAL NOT NULL, edited REAL NOT NULL,
              pinned INTEGER NOT NULL, position REAL NOT NULL, archived REAL, archived_by_pad INTEGER NOT NULL,
              deleted REAL, window TEXT)
            """)
        // What each note looked like when it was last synced. Older versions of the app ignore this table.
        try run("CREATE TABLE IF NOT EXISTS synced (id TEXT PRIMARY KEY, name TEXT NOT NULL, file TEXT NOT NULL)")
        guard found < Self.version else { return }
        // Version 2 adds a colour to every note. It only adds, so nothing written before can get lost.
        try run("BEGIN IMMEDIATE")
        do {
            if try text("SELECT count(*) FROM pragma_table_info('notes') WHERE name = 'colour'") == "0" { try run("ALTER TABLE notes ADD COLUMN colour TEXT") }
            try run("PRAGMA user_version = \(Self.version)")
            try run("COMMIT")
        } catch { sqlite3_exec(db, "ROLLBACK", nil, nil, nil); throw error }
    }

    private func problem() -> Problem { .unusable(db.map { String(cString: sqlite3_errmsg($0)) } ?? "Out of memory") }

    private func run(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw problem() }
    }

    private func text(_ sql: String) throws -> String {
        var q: OpaquePointer?
        defer { sqlite3_finalize(q) }
        guard sqlite3_prepare_v2(db, sql, -1, &q, nil) == SQLITE_OK, sqlite3_step(q) == SQLITE_ROW,
              let c = sqlite3_column_text(q, 0) else { throw problem() }
        return String(cString: c)
    }

    // MARK: Reading

    func loadAll() -> [Note] {
        queue.sync {
            var q: OpaquePointer?, list: [Note] = []
            defer { sqlite3_finalize(q) }
            let sql = "SELECT id, body, created, edited, pinned, position, archived, archived_by_pad, deleted, window, colour FROM notes"
            guard sqlite3_prepare_v2(db, sql, -1, &q, nil) == SQLITE_OK else { return [] }
            let string = { (i: Int32) -> String? in
                guard let bytes = sqlite3_column_blob(q, i) else { return sqlite3_column_type(q, i) == SQLITE_NULL ? nil : "" }
                return String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(q, i))), as: UTF8.self)
            }
            let date = { (i: Int32) in sqlite3_column_type(q, i) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(q, i)) }
            while sqlite3_step(q) == SQLITE_ROW {
                list.append(Note(id: string(0)!, body: string(1)!, created: date(2)!, edited: date(3)!,
                                 pinned: sqlite3_column_int(q, 4) != 0, position: sqlite3_column_double(q, 5), archived: date(6),
                                 archivedByPad: sqlite3_column_int(q, 7) != 0, deleted: date(8),
                                 window: string(9).flatMap { try? JSONDecoder().decode(Placement.self, from: Data($0.utf8)) }, colour: string(10).flatMap(NoteColour.init)))
            }
            return list
        }
    }

    func loadBases() -> [String: SyncBase] {
        queue.sync {
            writePending()
            var q: OpaquePointer?, list: [String: SyncBase] = [:]
            defer { sqlite3_finalize(q) }
            guard sqlite3_prepare_v2(db, "SELECT id, name, file FROM synced", -1, &q, nil) == SQLITE_OK else { return [:] }
            let string = { (i: Int32) in String(decoding: UnsafeRawBufferPointer(start: sqlite3_column_blob(q, i), count: Int(sqlite3_column_bytes(q, i))), as: UTF8.self) }
            while sqlite3_step(q) == SQLITE_ROW {
                if let note = try? SyncedNote.read(string(2)).note { list[string(0)] = SyncBase(name: string(1), note: note) }
            }
            return list
        }
    }

    // MARK: Writing

    func save(_ note: Note) { enqueue(note.id, note) }
    func purge(_ id: String) { enqueue(id, nil) }

    private func enqueue(_ id: String, _ note: Note?) {
        lock.lock(); pending.updateValue(note, forKey: id); lock.unlock()
        queue.async { self.writePending() }
    }

    func saveBase(_ id: String, _ base: SyncBase?) {
        lock.lock(); pendingBases.updateValue(base, forKey: id); lock.unlock()
        queue.async { self.writePending() }
    }

    /// Waits until everything is on disk.
    func flush() { queue.sync { self.writePending() } }

    private func writePending() {
        lock.lock(); let batch = pending, bases = pendingBases; pending = [:]; pendingBases = [:]; lock.unlock()
        guard !batch.isEmpty || !bases.isEmpty else { return }
        do {
            try run("BEGIN IMMEDIATE")
            for (id, note) in batch { try write(id, note) }
            for (id, base) in bases { try write(base: base, id) }
            try run("COMMIT")
            if failing { failing = false; DispatchQueue.main.async { self.onSaveProblem?(nil) } }
        } catch {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            // Keep the changes, unless something newer arrived meanwhile, and try again soon.
            lock.lock(); pending.merge(batch) { newer, _ in newer }; pendingBases.merge(bases) { newer, _ in newer }; lock.unlock()
            let message: String
            if case Problem.unusable(let text) = error { message = text } else { message = error.localizedDescription }
            NSLog("DesktopPad could not save: %@", message)
            failing = true
            DispatchQueue.main.async { self.onSaveProblem?(message) }
            queue.asyncAfter(deadline: .now() + 3) { self.writePending() }
        }
    }

    private func write(_ id: String, _ note: Note?) throws {
        var q: OpaquePointer?
        defer { sqlite3_finalize(q) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let bind = { (i: Int32, s: String) in _ = s.withCString { sqlite3_bind_text(q, i, $0, Int32(s.utf8.count), copy) } }
        guard let note else {
            guard sqlite3_prepare_v2(db, "DELETE FROM notes WHERE id = ?", -1, &q, nil) == SQLITE_OK else { throw problem() }
            bind(1, id)
            guard sqlite3_step(q) == SQLITE_DONE else { throw problem() }
            return
        }
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO notes (id, body, created, edited, pinned, position, archived, archived_by_pad, deleted, window, colour) VALUES (?,?,?,?,?,?,?,?,?,?,?)", -1, &q, nil) == SQLITE_OK else { throw problem() }
        let date = { (i: Int32, d: Date?) in _ = d.map { sqlite3_bind_double(q, i, $0.timeIntervalSince1970) } ?? sqlite3_bind_null(q, i) }
        bind(1, note.id); bind(2, note.body)
        date(3, note.created); date(4, note.edited)
        sqlite3_bind_int(q, 5, note.pinned ? 1 : 0)
        sqlite3_bind_double(q, 6, note.position)
        date(7, note.archived)
        sqlite3_bind_int(q, 8, note.archivedByPad ? 1 : 0)
        date(9, note.deleted)
        if let place = note.window, let json = try? JSONEncoder().encode(place) { bind(10, String(decoding: json, as: UTF8.self)) }
        if let colour = note.colour { bind(11, colour.rawValue) }
        guard sqlite3_step(q) == SQLITE_DONE else { throw problem() }
    }

    private func write(base: SyncBase?, _ id: String) throws {
        var q: OpaquePointer?
        defer { sqlite3_finalize(q) }
        guard sqlite3_prepare_v2(db, base == nil ? "DELETE FROM synced WHERE id = ?" : "INSERT OR REPLACE INTO synced (id, name, file) VALUES (?,?,?)", -1, &q, nil) == SQLITE_OK else { throw problem() }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, s) in ([id] + (base.map { [$0.name, $0.note.file] } ?? [])).enumerated() { _ = s.withCString { sqlite3_bind_text(q, Int32(i + 1), $0, Int32(s.utf8.count), copy) } }
        guard sqlite3_step(q) == SQLITE_DONE else { throw problem() }
    }

    // MARK: Text from the first test version, and unused images

    /// The first version kept one plain text file. Returns its text once, and keeps the file under a new name.
    func takeOldPadText() -> String? {
        let old = folder.appendingPathComponent("pad.txt")
        guard let text = try? String(contentsOf: old, encoding: .utf8) else { return nil }
        return text.allSatisfy(\.isWhitespace) ? nil : text
    }

    func finishOldPadText() {
        let old = folder.appendingPathComponent("pad.txt")
        guard FileManager.default.fileExists(atPath: old.path) else { return }
        flush()
        try? FileManager.default.moveItem(at: old, to: folder.appendingPathComponent("pad-imported.txt"))
    }

    /// Only touches files with names this app made up.
    func removeUnusedImages(keeping used: Set<String>) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: imageFolder.path)) ?? [] {
            let stem = (name as NSString).deletingPathExtension
            if UUID(uuidString: stem) != nil && !used.contains(name) {
                try? FileManager.default.removeItem(at: imageFolder.appendingPathComponent(name))
            }
        }
    }
}
