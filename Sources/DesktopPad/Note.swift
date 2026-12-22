import Foundation

/// Where a window sits: the display, and the distance from that display's top-left corner,
/// so it goes back to the same spot when a monitor is unplugged and connected again.
struct Placement: Codable, Equatable {
    var display: String
    var x: Double, top: Double, w: Double, h: Double
    var collapsed = false
}

/// One note. The body is Markdown, and it is the only copy of the content.
struct Note: Equatable {
    let id: String
    var body: String
    var created: Date
    var edited: Date
    var pinned = false
    /// Higher is nearer the top of the pad.
    var position: Double
    var archived: Date?
    /// True when the pad tidied the note away by itself.
    var archivedByPad = false
    var deleted: Date?
    /// Set while the note is pulled out into its own window.
    var window: Placement?
    /// Shown while "Colour for each note" is on.
    var colour: NoteColour?

    var isActive: Bool { archived == nil && deleted == nil }
    var isBlank: Bool { body.allSatisfy(\.isWhitespace) }

    /// False when there are only empty boxes, bullets or code blocks.
    var hasContent: Bool {
        Markdown.split(body).contains { segment in
            switch segment {
            case .image: return true
            case .table(let source): return Table(source: source)?.isBlank == false
            case .text(let text), .code(_, let text): return text.split(whereSeparator: \.isNewline).contains { !Markdown.plain(String($0)).isEmpty }
            }
        }
    }

    var title: String {
        for segment in Markdown.split(body) {
            switch segment {
            case .text(let text), .code(_, let text):
                for line in text.split(whereSeparator: \.isNewline) {
                    let plain = Markdown.plain(String(line))
                    if !plain.isEmpty { return String(plain.prefix(80)) }
                }
            case .image: continue
            case .table(let source):
                let names = (Table(source: source)?.rows[0] ?? []).map(Markdown.unmarked).filter { !$0.isEmpty }
                if !names.isEmpty { return String(names.joined(separator: ", ").prefix(80)) }
            }
        }
        return isBlank ? "New note" : body.contains("](images/") ? "Image" : body.contains("|") ? "Table" : "Note"
    }

    /// The last number on the last line of a table, for the pill.
    var tableTotal: String? {
        for case .table(let source) in Markdown.split(body) {
            if let table = Table(source: source), let last = (0..<table.columns).reversed().lazy.compactMap({ table.summaryText($0) }).first { return last }
        }
        return nil
    }

    /// Checklist progress, or nil when there is no checklist.
    var progress: (done: Int, total: Int)? {
        var done = 0, total = 0
        for case .text(let text) in Markdown.split(body) {
            for line in text.components(separatedBy: "\n") {
                if let prefix = Markdown.prefix(of: line), case .check(let on) = prefix.kind { total += 1; done += on ? 1 : 0 }
            }
        }
        return total > 0 ? (done, total) : nil
    }
}

/// All notes in memory, plus the rules for order, search and tidying. Every change is handed to the store.
final class NoteBook {
    private(set) var notes: [String: Note] = [:]
    /// The empty note waiting at the top of the pad. It joins the others once something is written in it.
    private(set) var draft = ""
    private var keys: [String: [UInt8]] = [:]
    private let store: NoteStore
    var now: () -> Date = Date.init
    /// Called after every change made on this Mac.
    var onChange: (() -> Void)?

    init(store: NoteStore) {
        self.store = store
        for note in store.loadAll() {
            if note.deleted != nil { store.purge(note.id) } else { set(note, save: false) }
        }
    }

    subscript(id: String) -> Note? { notes[id] }

    private func set(_ note: Note, save: Bool = true) {
        if notes[note.id]?.body != note.body { keys[note.id] = Array(Self.fold(Self.searchable(note.body)).utf8) }
        notes[note.id] = note
        if save { store.save(note); onChange?() }
    }

    // MARK: Lists

    /// Notes on the pad: pinned first, then the newest.
    var onPad: [Note] { sorted(notes.values.filter { $0.isActive && $0.window == nil && $0.id != draft }) }
    var pulledOut: [Note] { sorted(notes.values.filter { $0.isActive && $0.window != nil }) }
    var archive: [Note] {
        notes.values.filter { $0.archived != nil && $0.deleted == nil }
            .sorted { ($0.archived!, $0.id) > ($1.archived!, $1.id) }
    }
    var archiveCount: Int { notes.values.reduce(0) { $0 + ($1.archived != nil && $1.deleted == nil ? 1 : 0) } }

    private func sorted(_ list: [Note]) -> [Note] {
        list.sorted { $0.pinned != $1.pinned ? $0.pinned : ($0.position, $0.id) > ($1.position, $1.id) }
    }

    /// Lower case, without accents, and with the Turkish dotless i treated as i.
    /// The words of a note, without the lines and dashes that draw its tables.
    static func searchable(_ body: String) -> String {
        guard body.contains("|") else { return body }
        return Markdown.split(body).map { if case .table(let source) = $0, let table = Table(source: source) { return table.rows.map { $0.joined(separator: "\n") }.joined(separator: "\n") } else { return Markdown.source($0) } }.joined(separator: "\n")
    }
    static func fold(_ text: String) -> String {
        text.replacingOccurrences(of: "ı", with: "i")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    static func terms(_ query: String) -> [String] { query.split(whereSeparator: \.isWhitespace).map(String.init) }

    /// Every word must appear somewhere in the note. Archived notes come last.
    func search(_ query: String) -> [Note] {
        let terms = Self.terms(Self.fold(query)).map { Array($0.utf8) }
        guard !terms.isEmpty else { return onPad }
        let hit = { (note: Note) -> Bool in
            guard let key = self.keys[note.id] else { return false }
            return terms.allSatisfy { term in
                key.withUnsafeBytes { hay in term.withUnsafeBytes { memmem(hay.baseAddress!, hay.count, $0.baseAddress!, $0.count) != nil } }
            }
        }
        let found = notes.values.filter { $0.deleted == nil && !$0.body.isEmpty && hit($0) }
        return sorted(found.filter { $0.archived == nil }) + found.filter { $0.archived != nil }.sorted { ($0.archived!, $0.id) > ($1.archived!, $1.id) }
    }

    // MARK: Changes

    private var topPosition: Double { (notes.values.map(\.position).max() ?? 0) + 1 }

    @discardableResult
    func add(_ body: String) -> Note {
        let note = Note(id: UUID().uuidString, body: body, created: now(), edited: now(), position: topPosition)
        set(note)
        return note
    }

    /// Starts a fresh empty note at the top. It is not saved until something is written in it.
    /// The previous one joins the pad as the newest note, or disappears if nothing was written.
    func newDraft() {
        if var old = notes[draft] {
            if old.hasContent {
                old.created = now(); old.position = topPosition
                set(old)
            } else { notes[draft] = nil; keys[draft] = nil; store.purge(draft) }
        }
        let note = Note(id: UUID().uuidString, body: "", created: now(), edited: now(), position: topPosition)
        draft = note.id
        set(note, save: false)
    }

    func edit(_ id: String, body: String) {
        guard var note = notes[id], note.body != body else { return }
        note.body = body
        note.edited = now()
        set(note)
    }

    func setPinned(_ id: String, _ pinned: Bool) {
        guard var note = notes[id] else { return }
        note.pinned = pinned
        note.edited = now() // Otherwise an old note could be archived the moment it is unpinned.
        set(note)
    }

    func setColour(_ id: String, _ colour: NoteColour?) {
        guard var note = notes[id], note.colour != colour else { return }
        note.colour = colour
        if id == draft { notes[id] = note } else { set(note) }
    }

    /// Saves where a pulled-out note is. Pass nil to put it back on the pad.
    func setWindow(_ id: String, _ place: Placement?) {
        guard var note = notes[id], note.window != place else { return }
        if (note.window == nil) != (place == nil) { note.edited = now() }
        note.window = place
        set(note)
    }

    func archive(_ id: String) {
        guard var note = notes[id] else { return }
        note.archived = now(); note.archivedByPad = false; note.pinned = false; note.window = nil
        set(note)
    }

    func restore(_ id: String) {
        guard var note = notes[id] else { return }
        note.archived = nil; note.archivedByPad = false; note.edited = now(); note.position = topPosition
        set(note)
    }

    /// Hides the note at once. It leaves the disk when `purge` runs, so Undo still works until then.
    func delete(_ id: String) {
        guard var note = notes[id] else { return }
        note.deleted = now()
        set(note)
    }

    func purge(_ id: String) {
        guard notes[id]?.deleted != nil || notes[id]?.isBlank == true else { return }
        forget(id)
        onChange?()
    }

    // MARK: Changes from another Mac

    /// Takes over a note from the shared folder. Returns false when it was the same already.
    func receive(_ shared: SyncedNote) -> Bool {
        let old = notes[shared.id], note = shared.note(replacing: old)
        guard note != old else { return false }
        set(note, save: false)
        store.save(note)
        return true
    }
    /// Removes a note that was deleted on another Mac.
    func forget(_ id: String) {
        notes[id] = nil; keys[id] = nil
        store.purge(id)
    }

    /// Puts notes back exactly as they were, for Undo.
    func putBack(_ list: [Note], touch: Bool = false) {
        for var note in list {
            if touch { note.edited = now() }
            set(note)
        }
    }

    /// Moves a note next to another one. Both must be in the same group (pinned or not).
    func move(_ id: String, to index: Int) {
        guard var note = notes[id] else { return }
        let group = onPad.filter { $0.pinned == note.pinned && $0.id != id }
        let i = min(max(index, 0), group.count)
        let above = i > 0 ? group[i - 1].position : nil, below = i < group.count ? group[i].position : nil
        switch (above, below) {
        case (nil, nil): return
        case (nil, let b?): note.position = b + 1
        case (let a?, nil): note.position = a - 1
        case (let a?, let b?):
            note.position = (a + b) / 2
            if note.position == a || note.position == b { renumber(); return move(id, to: index) }
        }
        set(note)
    }

    private func renumber() {
        for (i, var note) in notes.values.sorted(by: { ($0.position, $0.id) < ($1.position, $1.id) }).enumerated() {
            note.position = Double(i + 1)
            set(note)
        }
    }

    /// Archives notes nobody touched for `days`. Pinned and pulled-out notes stay. Returns them as they were.
    func tidy(after days: Int, except: Set<String> = []) -> [Note] {
        guard days > 0 else { return [] }
        let limit = now().addingTimeInterval(-Double(days) * 86_400)
        let old = onPad.filter { !$0.pinned && $0.edited < limit && !except.contains($0.id) }
        for var note in old {
            note.archived = now(); note.archivedByPad = true
            set(note)
        }
        return old
    }

    /// Names of the image files that notes still use.
    var imagesInUse: Set<String> {
        var names = Set<String>()
        for note in notes.values {
            names.formUnion(Markdown.images(in: note.body))
        }
        return names
    }
}
