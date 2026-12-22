import AppKit

/// A note pulled out of the pad into its own small window.
final class NoteWindow: Surface, NoteHost {
    let id: String
    unowned let app: AppModel
    private(set) var list: PadList!
    private var close: IconButton!
    private static let minimum = NSSize(width: 180, height: 110)

    init(id: String, app: AppModel) {
        self.id = id; self.app = app
        super.init(title: "Note", stripName: "this note", size: NSSize(width: 280, height: 200), minSize: Self.minimum)
        list = PadList(host: self, isWindow: true)
        content.addSubview(list.scroll)
        close = IconButton("Return to the pad", .close) { [weak self] in self.map { $0.app.returnToPad($0.id) } }
        sheet.addSubview(close)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .fullScreenNone]
        panel.onMouseDown = { [weak self] in self?.panel.allowsKey = true }
        panel.onFocus = { [weak self] in self?.focusMoved() }
        panel.onUndo = { [weak self] in self?.app.undoToast() }
        panel.onCommand = { [weak self] event in self.map { $0.app.perform(event, in: $0) } ?? false }
        panel.onCancel = { [weak self] in self?.escape() }
        restorePlace()
        reload()
        restyle()
        if app.book[id]?.window?.h == 0 { fitHeight() }
        panel.orderFrontRegardless()
        panel.makeFirstResponder(nil)
    }

    /// A note opens just tall enough for its text.
    private func fitHeight() {
        let wanted = min(440, max(Self.minimum.height, (noteView?.frame.maxY ?? 0) + StripView.openHeight + 12)), old = panel.frame
        openSize.height = wanted
        panel.setFrame(Self.fitted(NSRect(x: old.minX, y: old.maxY - wanted, width: old.width, height: wanted), to: panel.screen), display: true)
        if let place = placement { placeChanged(place) }
    }

    /// Next to the pad, on the side with room, each one a little lower than the last.
    static func firstPlace(for note: Note, app: AppModel) -> Placement {
        let pad = app.pad.panel.frame, screen = app.pad.panel.screen ?? NSScreen.screens[0], n = Double(app.windows.count % 8) * 28
        let right = pad.maxX + 16, fits = right + 280 < screen.visibleFrame.maxX
        return Placement(display: displayID(screen), x: (fits ? right : pad.minX - 296) - screen.frame.minX + n, top: screen.frame.maxY - pad.maxY + n, w: 280, h: 0)
    }

    override var notes: PadList? { list }
    var searchTerms: [String] { [] }
    var canFold: Bool { false }
    var hasNoteBackgrounds: Bool { false }
    override var tint: NoteColour? { Look.coloursNotes ? app.book[id]?.colour : nil }
    var noteView: NoteView? { list.noteView(id) }
    override func placeNotes() { list?.place() }
    func reload() { list.show([.note(id)], message: ""); refreshPill(); panel.title = app.book[id]?.title ?? "Note" }
    func noteChangedHeight(_ view: NoteView) { list.place() }
    func noteLeave(_ view: NoteView, up: Bool) {}
    func escape() { panel.makeFirstResponder(nil); panel.releaseKeyboard(); panel.allowsKey = false }
    func windowDidResignKey(_ notification: Notification) { panel.allowsKey = false; panel.makeFirstResponder(nil); list.closeMore() }

    func reveal() {
        setCollapsed(false)
        panel.allowsKey = true
        panel.orderFrontRegardless()
        panel.makeKey()
        noteView?.focus()
    }

    override var pill: (title: String, detail: String) {
        guard let note = app.book[id] else { return ("Note", "") }
        return (note.title, note.progress.map { "\($0.done) of \($0.total)" } ?? note.tableTotal ?? "")
    }
    override func layoutContent() {
        close?.isHidden = isCollapsed
        close?.frame = NSRect(x: sheet.bounds.width - 28, y: 2, width: 22, height: 20)
        guard list != nil else { return }
        let old = list.scroll.frame.size
        list.scroll.frame = content.bounds.insetBy(dx: 0, dy: 0).divided(atDistance: 6, from: .maxYEdge).remainder
        if old != list.scroll.frame.size { list.place() }
    }
    override func arrange() { super.arrange(); close?.isHidden = isCollapsed }

    private var wasFocused = false
    private func focusMoved() {
        guard list != nil, let view = noteView else { return }
        view.focusMoved()
        let now = view.isFocused
        if wasFocused, !now { DispatchQueue.main.async { [weak self] in if let self, !(self.noteView?.isFocused ?? true) { self.app.leftNote(self.id) } } }
        wasFocused = now
        list.updateToolbar()
    }

    override func placeChanged(_ place: Placement) { app.book.setWindow(id, place) }
    func restorePlace() { if let place = app.book[id]?.window { restore(place) } }
}
