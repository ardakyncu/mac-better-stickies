import CryptoKit
import Foundation

/// How often each Mac changed the text. It shows whether one version was made from another, or both were written apart.
typealias Versions = [String: Int]

extension Versions {
    /// True when this version already includes everything in the other one.
    func includes(_ other: Versions) -> Bool { other.allSatisfy { self[$0.key, default: 0] >= $0.value } }
    func joined(_ other: Versions) -> Versions { merging(other) { Swift.max($0, $1) } }
    var line: String { sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ") }
    init(line: String) {
        self = [:]
        for pair in line.split(separator: " ") {
            let p = pair.split(separator: "=")
            if p.count == 2, let n = Int(p[1]), n > 0 { self[String(p[0])] = n }
        }
    }
}

/// The part of a note that all Macs share, and the text file it is kept in.
/// Where a window sits stays on each Mac.
struct SyncedNote: Equatable {
    enum Unreadable: Error { case notOurs, newerVersion }
    static let format = 1

    var id: String, body: String
    /// Milliseconds since 1970, so that a date is the same after writing and reading it.
    var created: Int64, edited: Int64
    var pinned = false, position: Double
    var archived: Int64?, archivedByPad = false
    var colour: NoteColour?
    var versions: Versions = [:]

    init(_ note: Note, versions: Versions = [:]) {
        id = note.id; body = note.body
        created = Self.ms(note.created); edited = Self.ms(note.edited)
        pinned = note.pinned; position = note.position
        archived = note.archived.map(Self.ms); archivedByPad = note.archived != nil && note.archivedByPad
        colour = note.colour
        self.versions = versions
    }

    static func ms(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
    static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }

    /// The note as this Mac shows it. `old` is the same note before, if it was here already.
    func note(replacing old: Note?) -> Note {
        // Dates keep their exact value when nothing changed.
        let date = { (new: Int64, old: Date?) in old.flatMap { Self.ms($0) == new ? $0 : nil } ?? Self.date(new) }
        return Note(id: id, body: body, created: date(created, old?.created), edited: date(edited, old?.edited), pinned: pinned, position: position,
                    archived: archived.map { date($0, old?.archived) }, archivedByPad: archivedByPad, deleted: nil,
                    window: archived == nil ? old?.window : nil, colour: colour)
    }

    // MARK: The file

    static func fingerprint(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined() }

    var file: String {
        var lines = ["---", "desktop-pad: \(Self.format)", "id: \(id)", "created: \(Self.stamp(created))", "edited: \(Self.stamp(edited))", "position: \(position)"]
        if pinned { lines.append("pinned: yes") }
        if let archived { lines.append("archived: \(Self.stamp(archived))\(archivedByPad ? " by the pad" : "")") }
        if let colour { lines.append("colour: \(colour.rawValue)") }
        lines += ["versions: \(versions.line)", "text: \(Self.fingerprint(body))", "---"]
        return lines.joined(separator: "\n") + "\n" + body + "\n"
    }

    /// Reads a file. Text that was changed by hand, in another app, counts as a newer version.
    /// `isByHand` then says that the file should be written again.
    static func read(_ text: String, changed: Date? = nil) throws -> (note: SyncedNote, isByHand: Bool) {
        var text = text
        if text.hasPrefix("\u{feff}") { text.removeFirst() }
        if (text as NSString).hasPrefix("---\r\n") { text = text.replacingOccurrences(of: "\r\n", with: "\n") }
        let ns = text as NSString
        guard ns.hasPrefix("---\n") else { throw Unreadable.notOurs }
        let end = ns.range(of: "\n---\n", options: .literal, range: NSRange(location: 3, length: ns.length - 3))
        guard end.location != NSNotFound else { throw Unreadable.notOurs }
        var fields: [String: String] = [:]
        for line in ns.substring(with: NSRange(location: 4, length: max(0, end.location - 4))).components(separatedBy: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            fields[String(line[..<colon])] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard let format = fields["desktop-pad"].flatMap(Int.init) else { throw Unreadable.notOurs }
        guard format <= Self.format else { throw Unreadable.newerVersion }
        guard let id = fields["id"], UUID(uuidString: id) != nil, let created = fields["created"].flatMap(ms(stamp:)), let edited = fields["edited"].flatMap(ms(stamp:)),
              let position = fields["position"].flatMap(Double.init), position.isFinite else { throw Unreadable.notOurs }
        var body = ns.substring(from: NSMaxRange(end))
        if (body as NSString).hasSuffix("\n") { body = (body as NSString).substring(to: (body as NSString).length - 1) }
        var note = SyncedNote(Note(id: id, body: body, created: date(created), edited: date(edited), position: position), versions: Versions(line: fields["versions"] ?? ""))
        note.pinned = fields["pinned"] == "yes"
        if let a = fields["archived"], let when = ms(stamp: String(a.prefix(24))) { note.archived = when; note.archivedByPad = a.hasSuffix("by the pad") }
        note.colour = fields["colour"].flatMap(NoteColour.init)
        guard fields["text"] != fingerprint(body) else { return (note, false) }
        note.versions["hand", default: 0] += 1
        if let changed { note.edited = max(note.edited, ms(changed)) }
        return (note, true)
    }

    private static let clock: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.timeZone = TimeZone(identifier: "UTC"); return f }()
    /// "2026-12-22T09:30:00.125Z", always 24 characters.
    static func stamp(_ ms: Int64) -> String {
        let ms = min(max(ms, 0), 253_402_300_799_999), part = String(format: "%03d", Int(ms % 1000))
        return String(clock.string(from: Date(timeIntervalSince1970: Double(ms / 1000))).dropLast()) + ".\(part)Z"
    }
    static func ms(stamp: String) -> Int64? {
        guard stamp.count == 24, stamp.hasSuffix("Z"), let part = Int64(stamp.dropFirst(20).prefix(3)), let whole = clock.date(from: stamp.prefix(19) + "Z") else { return nil }
        return Int64(whole.timeIntervalSince1970) * 1000 + part
    }

    /// "Trip to Rome 3f2a9c.md". The letters at the end keep two notes with the same title apart.
    var fileName: String {
        let title = Note(id: id, body: body, created: Date(), edited: Date(), position: 0).title
        let safe = title.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)).joined(separator: " ")
            .split(separator: " ").joined(separator: " ").drop { $0 == "." || $0 == "~" }
        // iCloud Drive accepts 255 bytes, and some letters need several.
        var short = String(safe.prefix(50))
        while short.utf8.count > 180 { short.removeLast() }
        short = short.trimmingCharacters(in: .whitespaces)
        return "\(short.isEmpty ? "Note" : short) \(id.prefix(6).lowercased()).md"
    }

    // MARK: Two versions of one note

    /// The same extra note on every Mac that meets the same two versions, so it is added only once.
    var asCopy: SyncedNote {
        var copy = self
        let h = Array(SHA256.hash(data: Data("\(id)\n\(body)".utf8)))
        copy.id = UUID(uuid: (h[0], h[1], h[2], h[3], h[4], h[5], h[6] & 0x0f | 0x80, h[7], h[8] & 0x3f | 0x80, h[9], h[10], h[11], h[12], h[13], h[14], h[15])).uuidString
        copy.pinned = false; copy.position = position - 0.5
        copy.versions = ["copy": 1]
        return copy
    }

    /// Joins this Mac's note with another version of it. `base` is what both had in common the last time.
    /// When both texts were changed apart, one keeps its place and the other is returned as `copy`.
    static func merge(ours: SyncedNote, theirs: SyncedNote, base: SyncedNote?, mac: String) -> (note: SyncedNote, copy: SyncedNote?) {
        var out = theirs, copy: SyncedNote?
        // Changed here, and not written to the folder yet.
        let isNew = base.map { $0.body != ours.body } ?? true
        let all = ours.versions.joined(theirs.versions)
        out.versions = all
        if ours.body != theirs.body {
            if isNew {
                // The note you are writing in keeps its place.
                out.body = ours.body
                out.versions[mac] = all[mac, default: 0] + 1
                if base == nil || !ours.versions.includes(theirs.versions) { copy = theirs.asCopy }
            } else if theirs.versions != ours.versions, theirs.versions.includes(ours.versions) {
                out.body = theirs.body
            } else if theirs.versions != ours.versions, ours.versions.includes(theirs.versions) {
                out.body = ours.body
            } else { copy = ours.asCopy }
        }
        if let c = copy, c.body.allSatisfy(\.isWhitespace) { copy = nil }
        // Everything else: whoever changed it wins, and the shared folder decides when both did.
        func pick<T: Equatable>(_ value: (SyncedNote) -> T) -> T {
            guard let base else { return value(theirs) }
            return value(theirs) == value(base) ? value(ours) : value(theirs)
        }
        out.pinned = pick(\.pinned); out.position = pick(\.position); out.colour = pick(\.colour)
        let from = pick { [$0.archived ?? -1, $0.archivedByPad ? 1 : 0] }
        out.archived = from[0] < 0 ? nil : from[0]; out.archivedByPad = from[1] == 1
        out.created = min(ours.created, theirs.created); out.edited = max(ours.edited, theirs.edited)
        // The pad on one Mac may not tidy away what you used on the other one meanwhile.
        if out.archivedByPad, let base, base.archived == nil {
            let other = theirs.archived == nil ? theirs : ours
            if other.archived == nil, other.edited > base.edited { out.archived = nil; out.archivedByPad = false }
        }
        return (out, copy)
    }
}
