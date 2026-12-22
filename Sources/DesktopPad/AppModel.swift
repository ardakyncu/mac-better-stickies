import AppKit

/// Ties the notes to the windows: actions, messages with Undo, and tidying.
final class AppModel {
    struct Toast { var text: String; var undo: (() -> Void)?; var finish: (() -> Void)?; var waitsForPad: Bool }

    let store: DiskStore, book: NoteBook, defaults: UserDefaults, sync: CloudSync
    private(set) var pad: PadController!
    private(set) lazy var appearance = AppearancePanel(app: self)
    private(set) lazy var shortcutPanel = ShortcutPanel(app: self)
    private(set) var intro: IntroPanel?
    /// True until you type something: then Undo brings back the note, not your last words.
    private(set) var toastIsLatest = false
    private(set) var windows: [String: NoteWindow] = [:]
    private var histories: [String: NoteHistory] = [:]
    private(set) var toast: Toast?
    /// Seconds a message stays: with Undo, and without.
    static var toastTime = (undo: 8.0, plain: 3.0)
    private var toastTimer: Timer?, tidyTimer: Timer?
    /// Shown in the pad until it is solved.
    private(set) var problem: String? { didSet { pad?.refreshFooter() } }
    /// The same for syncing, so that one cannot hide the other.
    private(set) var syncProblem: String? { didSet { if syncProblem != oldValue { pad?.refreshFooter() } } }
    var imageFolder: URL { store.imageFolder }
    var archiveDays: Int {
        get { defaults.object(forKey: "archiveDays") as? Int ?? 14 }
        set { defaults.set(newValue, forKey: "archiveDays"); tidy() }
    }

    init(folder: URL, defaults: UserDefaults, shared: SyncFolder, mac: String = CloudSync.thisMac) throws {
        self.defaults = defaults
        let saved = defaults.data(forKey: "look").flatMap { try? JSONDecoder().decode(Theme.self, from: $0) }
        Look.use(saved ?? .plain, coloursNotes: defaults.bool(forKey: "coloursNotes"))
        store = try DiskStore(folder: folder)
        book = NoteBook(store: store)
        sync = CloudSync(folder: shared, book: book, store: store, mac: mac)
        if let text = store.takeOldPadText() { book.add(text.trimmingCharacters(in: .newlines)) }
        store.finishOldPadText()
        for note in book.notes.values where note.isBlank { book.purge(note.id) }
        book.newDraft()
        store.removeUnusedImages(keeping: book.imagesInUse)
        store.onSaveProblem = { [weak self] in self?.problem = $0.map { "Not saved yet: \($0)" } }
        pad = PadController(app: self)
        pad.restyle()
        syncWindows()
        if let file = store.recovered { problem = "The notes file was damaged. It is kept as \(file.lastPathComponent)." }
        sync.isBusy = { [weak self] id in self?.isComposing(id) ?? false }
        sync.onArrival = { [weak self] copies in self?.arrived(copies) }
        sync.onStatus = { [weak self] in if case .problem(let text) = $0 { self?.syncProblem = text } else if $0 != .working { self?.syncProblem = nil } }
        // Other Macs may have used these notes since. Hear from them first.
        if syncs { sync.start(); DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.tidy() } } else { tidy() }
        tidyTimer = .scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.tidy() }
        // "Reduce transparency" and "Increase contrast" in System Settings count at once.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Look.use(Look.theme, coloursNotes: Look.coloursNotes); self?.restyle()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.pad.restorePlace()
            self?.windows.values.forEach { $0.restorePlace() }
        }
    }

    func history(_ id: String) -> NoteHistory {
        if let h = histories[id] { return h }
        let h = NoteHistory(); histories[id] = h
        return h
    }

    /// Brings every window in line with the notes.
    func refresh() {
        syncWindows()
        pad.reload()
        windows.values.forEach { $0.reload() }
    }

    private func syncWindows() {
        let out = Set(book.pulledOut.map(\.id))
        for (id, window) in windows where !out.contains(id) { window.panel.orderOut(nil); windows[id] = nil }
        for id in out where windows[id] == nil { windows[id] = NoteWindow(id: id, app: self) }
    }

    // MARK: Introduction

    /// Only the very first time, and never for someone who already has notes.
    func introduce() { if !defaults.bool(forKey: "introduced"), !book.notes.values.contains(where: { !$0.isBlank }) { showIntro() } }
    func showIntro() {
        if intro == nil { intro = IntroPanel(app: self) }
        intro?.show()
    }
    func tried(_ step: IntroPanel.Step) { intro?.did(step) }

    func noteEdited(_ id: String) { toastIsLatest = false; if book[id]?.isBlank == false { tried(.write) };  pad.refreshPill(); windows[id]?.refreshPill() }

    // MARK: Shortcut

    /// Nil when there should be none.
    var shortcut: Shortcut? {
        guard let saved = defaults.data(forKey: "shortcut") else { return .standard }
        return saved.isEmpty ? nil : (try? JSONDecoder().decode(Shortcut.self, from: saved)) ?? .standard
    }
    func setShortcut(_ new: Shortcut?) -> Bool {
        guard pad.hotKey.use(new) else { return false }
        if intro?.isOpen == true { intro?.refresh() }
        defaults.set(new.flatMap { try? JSONEncoder().encode($0) } ?? Data(), forKey: "shortcut")
        return true
    }

    // MARK: Sync

    var syncs: Bool {
        get { defaults.bool(forKey: "syncs") }
        set {
            guard newValue != syncs else { return }
            defaults.set(newValue, forKey: "syncs")
            if newValue { sync.start(); say("Sync is on") } else { sync.stop(); syncProblem = nil; say("Sync is off. Your notes stay here and in iCloud Drive.") }
        }
    }
    private func isComposing(_ id: String) -> Bool {
        (pad.list.noteViews + windows.values.flatMap(\.list.noteViews)).contains { $0.id == id && $0.isComposing }
    }
    private func arrived(_ copies: Int) {
        refresh()
        windows.values.forEach { $0.restyle() }
        if copies > 0, toast?.undo == nil { say(copies == 1 ? "A note was edited on two Macs. Both versions are here." : "\(copies) notes were edited on two Macs. Both versions are here.", waitsForPad: true) }
    }

    // MARK: Appearance

    func setLook(_ theme: Theme, coloursNotes: Bool) {
        guard theme != Look.theme || coloursNotes != Look.coloursNotes else { return }
        Look.use(theme, coloursNotes: coloursNotes)
        if let data = try? JSONEncoder().encode(theme) { defaults.set(data, forKey: "look") }
        defaults.set(coloursNotes, forKey: "coloursNotes")
        restyle()
    }
    private func restyle() {
        pad.restyle()
        windows.values.forEach { $0.restyle() }
        if appearance.isOpen { appearance.refresh() }
    }
    func setColour(_ id: String, _ colour: NoteColour?) {
        book.setColour(id, colour)
        refresh()
        windows[id]?.restyle()
    }

    // MARK: Actions

    func pin(_ id: String) { keepDraft(id); book.setPinned(id, !(book[id]?.pinned ?? false)); refresh() }

    func archive(_ id: String) {
        keepDraft(id)
        guard let old = book[id] else { return }
        if old.isBlank { return delete(id) }
        book.archive(id)
        refresh()
        say("Moved to the archive", undo: { [weak self] in self?.book.putBack([old]); self?.refresh() })
    }

    func delete(_ id: String) {
        keepDraft(id)
        guard let old = book[id] else { return }
        book.delete(id)
        refresh()
        say("Note deleted", undo: { [weak self] in self?.book.putBack([old]); self?.refresh() },
            finish: { [weak self] in self?.book.purge(id); self?.histories[id] = nil })
    }

    func restore(_ id: String) {
        guard let old = book[id] else { return }
        book.restore(id)
        refresh()
        say("Back on the pad", undo: { [weak self] in self?.book.putBack([old]); self?.refresh() })
    }

    func pullOut(_ id: String) {
        keepDraft(id)
        guard let note = book[id] else { return }
        book.setWindow(id, NoteWindow.firstPlace(for: note, app: self))
        refresh()
    }
    func returnToPad(_ id: String) { book.setWindow(id, nil); refresh() }
    func reveal(_ id: String) { windows[id]?.reveal() }

    /// The note being written becomes an ordinary one, and a new empty one takes its place.
    func keepDraft(_ id: String) {
        guard id == book.draft else { return }
        book.newDraft()
        if book[id] == nil { histories[id] = nil }
        pad.reload(animated: true)
    }

    /// An empty note disappears as soon as you leave it.
    func leftNote(_ id: String) {
        if id == book.draft {
            // Nothing written yet: it simply stays, ready for next time.
            if book[id]?.isBlank == false || histories[id] != nil { keepDraft(id) }
            return
        }
        guard let note = book[id], note.isBlank else { return }
        let last = histories[id]?.past.last { !$0.body.allSatisfy(\.isWhitespace) }
        book.purge(id)
        histories[id] = nil
        refresh()
        if let last {
            say("Empty note removed", undo: { [weak self] in
                var old = note; old.body = last.body
                self?.book.putBack([old]); self?.refresh()
            })
        }
    }

    func tidy() {
        guard pad != nil else { return }
        let old = book.tidy(after: archiveDays, except: Set([pad.focusedNote].compactMap { $0 }))
        guard !old.isEmpty else { return }
        refresh()
        let text = old.count == 1 ? "1 note" : "\(old.count) notes"
        say("\(text) untouched for \(archiveDays) days, now archived", undo: { [weak self] in self?.book.putBack(old, touch: true); self?.refresh() }, waitsForPad: true)
    }

    func keep(_ file: ImageFile) -> String? {
        let name = "\(UUID().uuidString).\(file.ending)"
        do { try file.data.write(to: imageFolder.appendingPathComponent(name), options: .atomic); return name } catch { return nil }
    }

    func copy(_ text: String, _ message: String) {
        Clipboard.board.clearContents()
        Clipboard.board.setString(text, forType: .string)
        say(message)
    }

    // MARK: Messages

    func say(_ text: String, undo: (() -> Void)? = nil, finish: (() -> Void)? = nil, waitsForPad: Bool = false) {
        endToast()
        toast = Toast(text: text, undo: undo, finish: finish, waitsForPad: waitsForPad)
        toastIsLatest = undo != nil && !waitsForPad
        if !waitsForPad || pad.place == .front { startToastTimer() }
        pad.refreshFooter()
    }
    /// Messages that appeared while the pad was behind other windows wait until you can see them.
    func startToastTimer() {
        guard let toast else { return }
        toastTimer?.invalidate()
        toastTimer = .scheduledTimer(withTimeInterval: (toast.undo == nil ? Self.toastTime.plain : Self.toastTime.undo) * (Voice.isOn ? 3 : 1), repeats: false) { [weak self] _ in self?.endToast() }
    }
    private func endToast() {
        toastTimer?.invalidate(); toastTimer = nil
        let old = toast
        toast = nil
        old?.finish?()
        pad.refreshFooter()
    }
    var canUndoToast: Bool { toast?.undo != nil }
    func undoToast() {
        guard let undo = toast?.undo else { return }
        toastTimer?.invalidate(); toastTimer = nil; toast = nil
        undo()
        pad.refreshFooter()
    }

    func quit() {
        endToast()
        sync.finish()
        store.flush()
    }
}
