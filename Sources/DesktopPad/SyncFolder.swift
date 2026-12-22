import Foundation

/// The shared folder: one text file per note, their images, and a list of deleted notes.
/// Everything here runs in the background, because macOS may first ask for permission or download a file.
final class SyncFolder {
    struct File { var name: String, text: String, note: SyncedNote, isByHand: Bool, hasOtherVersions = false }
    struct Snapshot {
        /// Every version of each note. The first one keeps its file.
        var files: [String: [File]] = [:]
        /// Files that are still in iCloud and not on this Mac yet.
        var waiting: Set<String> = []
        var deleted: [String: Versions] = [:]
        var hasNewerFormat = false
        /// Our own files that iCloud has not uploaded yet.
        var uploading = 0
    }
    enum Job {
        /// `seen` is what each file held when the decision was made. If it changed since, nothing is written.
        case write(SyncedNote, name: String?, seen: [File])
        case delete(id: String, versions: Versions, seen: [File])
        case undelete(id: String)
    }
    enum Problem: Error { case off, notAllowed, changedMeanwhile, other(String) }

    let root: URL
    /// True for the real iCloud Drive. Tests use an ordinary folder.
    private let isCloud: Bool
    var images: URL { root.appendingPathComponent("images", isDirectory: true) }
    private var deletedFolder: URL { root.appendingPathComponent("deleted", isDirectory: true) }
    private let files = FileManager.default
    private var cache: [String: (stamp: String, file: File)] = [:]
    private var deletedCache: [String: Versions] = [:]
    /// Versions that iCloud set aside because two Macs wrote the same file. Tests put their own here.
    var otherVersions: ((URL) -> [String])?
    private static func setAside(_ url: URL) -> [String] {
        (NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []).compactMap { try? String(contentsOf: $0.url, encoding: .utf8) }
    }
    var settleVersions: (URL) -> Void = { url in
        for v in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [] { v.isResolved = true }
        try? NSFileVersion.removeOtherVersionsOfItem(at: url)
    }

    init(root: URL, isCloud: Bool) { self.root = root; self.isCloud = isCloud }

    static var iCloudDrive: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true) }

    private func explain(_ error: Error) -> Problem {
        if let p = error as? Problem { return p }
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain, [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(e.code) { return .notAllowed }
        return .other(e.localizedDescription)
    }

    // MARK: Reading

    func prepare() throws {
        if isCloud {
            let parent = root.deletingLastPathComponent()
            guard files.ubiquityIdentityToken != nil, (try? parent.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true else { throw Problem.off }
        }
        do { for f in [root, images, deletedFolder] { try files.createDirectory(at: f, withIntermediateDirectories: isCloud ? false : true) } } catch let e as NSError where e.code == NSFileWriteFileExistsError {
            // Usual case: the first folder was there. Make sure of the other two.
            do { for f in [images, deletedFolder] where !files.fileExists(atPath: f.path) { try files.createDirectory(at: f, withIntermediateDirectories: false) } } catch { throw explain(error) }
        } catch { throw explain(error) }
    }

    /// Reads what changed since the last time. Throws when the folder cannot be read, so that it never looks empty by mistake.
    func snapshot() throws -> Snapshot {
        try prepare()
        var out = Snapshot(), all: [File] = []
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .generationIdentifierKey, .isRegularFileKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemHasUnresolvedConflictsKey]
        let list: [URL]
        do { list = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) } catch { throw explain(error) }
        var fresh: [String: (stamp: String, file: File)] = [:]
        for url in list where url.pathExtension.lowercased() == "md" {
            let name = url.lastPathComponent
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            if let s = v.ubiquitousItemDownloadingStatus, s != .current {
                try? files.startDownloadingUbiquitousItem(at: url)
                out.waiting.insert(name); continue
            }
            if v.ubiquitousItemIsUploaded == false { out.uploading += 1 }
            let apart = otherVersions?(url) ?? (isCloud && v.ubiquitousItemHasUnresolvedConflicts == true ? Self.setAside(url) : [])
            let stamp = "\(v.contentModificationDate?.timeIntervalSince1970 ?? 0) \(v.fileSize ?? 0) \(v.generationIdentifier.map { "\($0)" } ?? "")"
            var file: File
            if let old = cache[name], old.stamp == stamp { file = old.file } else {
                guard let text = read(url) else { out.waiting.insert(name); continue }
                do {
                    let (note, isByHand) = try SyncedNote.read(text, changed: v.contentModificationDate)
                    file = File(name: name, text: text, note: note, isByHand: isByHand)
                } catch SyncedNote.Unreadable.newerVersion { out.hasNewerFormat = true; out.waiting.insert(name); continue } catch {
                    // Not one of ours, or damaged. It is left alone, and a note that was in it gets a new file.
                    continue
                }
            }
            fresh[name] = (stamp, file)
            let others = apart.compactMap { t in (try? SyncedNote.read(t).note).map { (t, $0) } }
            file.hasOtherVersions = !others.isEmpty
            all.append(file)
            for (text, other) in others where other.id == file.note.id {
                all.append(File(name: name, text: text, note: other, isByHand: false, hasOtherVersions: true))
            }
        }
        cache = fresh
        // A stable order makes every Mac keep the same file when there are two for one note.
        for f in all.enumerated().sorted(by: { ($0.element.name, $0.offset) < ($1.element.name, $1.offset) }).map(\.element) { out.files[f.note.id, default: []].append(f) }

        let gone: [URL]
        do { gone = try files.contentsOfDirectory(at: deletedFolder, includingPropertiesForKeys: [.ubiquitousItemDownloadingStatusKey], options: [.skipsHiddenFiles]) } catch { throw explain(error) }
        var known: [String: Versions] = [:]
        for url in gone {
            let id = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "txt", UUID(uuidString: id) != nil else { continue }
            if let v = deletedCache[id] { known[id] = v; continue }
            if let s = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus, s != .current { try? files.startDownloadingUbiquitousItem(at: url); continue }
            guard let text = read(url), let line = text.components(separatedBy: "\n").first(where: { $0.hasPrefix("versions: ") }) else { continue }
            known[id] = Versions(line: String(line.dropFirst(10)))
        }
        deletedCache = known
        out.deleted = known
        return out
    }

    private func read(_ url: URL) -> String? {
        var text: String?, problem: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) { text = (try? Data(contentsOf: $0)).flatMap { String(data: $0, encoding: .utf8) } }
        return text
    }

    // MARK: Writing

    /// Returns the name of the note's file, if it still has one.
    func run(_ job: Job) throws -> String? {
        do {
            switch job {
            case .write(let note, let name, let seen):
                try check(seen)
                let target = try place(for: note, name: name, seen: seen)
                if let old = seen.first?.name, old != target { try move(old, to: target) }
                try write(note.file, to: root.appendingPathComponent(target))
                for name in Set(seen.map(\.name)) where name != target && name != seen.first?.name { try remove(root.appendingPathComponent(name)) }
                if seen.contains(where: \.hasOtherVersions) { settleVersions(root.appendingPathComponent(target)) }
                return target
            case .delete(let id, let versions, let seen):
                try check(seen)
                try write("This note was deleted. The file tells your other Macs.\nversions: \(versions.line)\n", to: deletedFolder.appendingPathComponent(id + ".txt"))
                deletedCache[id] = nil
                for name in Set(seen.map(\.name)) { try remove(root.appendingPathComponent(name)) }
                return nil
            case .undelete(let id):
                try remove(deletedFolder.appendingPathComponent(id + ".txt"))
                return nil
            }
        } catch { throw explain(error) }
    }

    private func check(_ seen: [File]) throws {
        var checked = Set<String>()
        for f in seen where checked.insert(f.name).inserted {
            guard read(root.appendingPathComponent(f.name)) == f.text else { throw Problem.changedMeanwhile }
        }
    }

    private func place(for note: SyncedNote, name: String?, seen: [File]) throws -> String {
        let mine = Set(seen.map(\.name)), wanted = name ?? note.fileName
        if mine.contains(wanted) || !files.fileExists(atPath: root.appendingPathComponent(wanted).path) { return wanted }
        let safe = "Note \(note.id.lowercased()).md"
        if mine.contains(safe) || !files.fileExists(atPath: root.appendingPathComponent(safe).path) { return safe }
        throw Problem.changedMeanwhile
    }

    private func write(_ text: String, to url: URL) throws {
        var problem: NSError?, inner: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &problem) { do { try Data(text.utf8).write(to: $0, options: .atomic) } catch { inner = error } }
        if let e = problem ?? inner { throw e }
    }
    private func move(_ old: String, to new: String) throws {
        let a = root.appendingPathComponent(old), b = root.appendingPathComponent(new)
        var problem: NSError?, inner: Error?
        let c = NSFileCoordinator()
        c.coordinate(writingItemAt: a, options: .forMoving, writingItemAt: b, options: .forReplacing, error: &problem) { a, b in
            do { try files.moveItem(at: a, to: b); c.item(at: a, didMoveTo: b) } catch { inner = error }
        }
        if let e = problem ?? inner { throw e }
    }
    private func remove(_ url: URL) throws {
        guard files.fileExists(atPath: url.path) else { return }
        var problem: NSError?, inner: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &problem) { do { try files.removeItem(at: $0) } catch { inner = error } }
        if let e = problem ?? inner { throw e }
    }

    // MARK: Images

    /// Copies images that notes use in both directions. Images never change, so a name is enough to compare them.
    func exchangeImages(_ used: Set<String>, with local: URL) throws -> (arrived: Bool, waiting: Int) {
        guard !used.isEmpty else { return (false, 0) }
        var arrived = false, waiting = 0
        let here = Set((try? files.contentsOfDirectory(atPath: local.path)) ?? []), there: Set<String>
        do { there = Set(try files.contentsOfDirectory(atPath: images.path)) } catch { throw explain(error) }
        for name in used {
            let mine = local.appendingPathComponent(name), shared = images.appendingPathComponent(name)
            do {
                if here.contains(name), !there.contains(name) { try Data(contentsOf: mine).write(to: shared, options: .atomic) } else if !here.contains(name) {
                    guard there.contains(name) else { waiting += 1; continue }
                    if let s = (try? shared.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus, s != .current {
                        try? files.startDownloadingUbiquitousItem(at: shared); waiting += 1; continue
                    }
                    try Data(contentsOf: shared).write(to: mine, options: .atomic); arrived = true
                }
            } catch { throw explain(error) }
        }
        return (arrived, waiting)
    }
    func removeImages(_ names: Set<String>) { for name in names { try? remove(images.appendingPathComponent(name)) } }
}
