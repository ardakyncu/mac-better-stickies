import AppKit
import Carbon.HIToolbox

/// The pad on the desktop.
final class PadController: Surface, NoteHost, NSTextFieldDelegate {
    enum Place { case desktop, front }

    unowned let app: AppModel
    private(set) var place = Place.desktop
    private(set) var hotKey: HotKey!
    private(set) var list: PadList!
    let search = SearchBox()
    private var look: IconButton!
    private let hint = label(), footer = FooterView()
    private(set) var query = "", showsArchive = false
    private var changingPlace = false, menuIsOpen = false, leftFront: Date?, lastFocused: String?, countTimer: Timer?

    /// Just above the desktop icons, and below every ordinary window.
    static let desktopLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)

    init(app: AppModel) {
        self.app = app
        super.init(title: "Pad", stripName: "the pad", size: NSSize(width: 360, height: 520), minSize: NSSize(width: 250, height: 200))
        list = PadList(host: self, isWindow: false)
        look = IconButton("Appearance", .appearance) { [weak self] in self?.app.appearance.toggle() }
        [list.scroll, search, look, hint, footer].forEach(content.addSubview)
        search.field.delegate = self
        search.onClear = { [weak self] in self?.setQuery(""); self?.focusSearch() }
        footer.onArchive = { [weak self] in self?.toggleArchive() }
        footer.onUndo = { [weak self] in self?.app.undoToast() }
        panel.onMouseDown = { [weak self] in if self?.place == .desktop { self?.bringForward(focus: false) } }
        panel.onFocus = { [weak self] in self?.focusMoved() }
        panel.onUndo = { [weak self] in self?.app.undoToast() }
        panel.onCommand = { [weak self] event in self.map { $0.app.perform(event, in: $0) } ?? false }
        panel.onCancel = { [weak self] in self?.cancel() }
        hotKey = HotKey(app.shortcut) { [weak self] in self?.toggle() }
        restorePlace()
        applyPlace(.desktop)
        reload()
        panel.orderFrontRegardless()
        panel.makeFirstResponder(nil) // AppKit picks the search field by itself.
    }

    // MARK: Desktop and front

    func toggle() {
        if place == .front, !isCollapsed, panel.isKeyWindow || PadPanel.isQuiet { sendToDesktop() } else {
            setCollapsed(false)
            bringForward(focus: true)
        }
    }

    /// Takes the pad off the screen until it is asked for again. Notes in their own windows stay.
    func hide() { sendToDesktop(); panel.orderOut(nil) }

    /// The menu in the menu bar takes the keyboard. The pad stays where it is until that menu is done.
    func menuOpened() {
        menuIsOpen = true
        // Depending on the order of things, the pad may have been sent back a moment ago because of this very click.
        if let left = leftFront, Date().timeIntervalSince(left) < 0.4, place == .desktop { applyPlace(.front); panel.orderFrontRegardless() }
    }
    func menuClosed() {
        menuIsOpen = false; leftFront = nil
        // Runs after the chosen menu item.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, !self.menuIsOpen, self.place == .front, self.panel.isVisible, !PadPanel.isQuiet, !self.panel.isKeyWindow else { return }
            if self.app.appearance.isOpen { self.keyboardLeft() } else { self.panel.makeKey() }
        }
    }

    private func applyPlace(_ new: Place) {
        place = new
        panel.allowsKey = new == .front
        panel.level = new == .front ? .floating : Self.desktopLevel
        panel.collectionBehavior = new == .front
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            : [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
    }

    func bringForward(focus: Bool) {
        applyPlace(.front)
        panel.orderFrontRegardless()
        panel.makeKey()
        if focus && !isCollapsed { newNote() }
        app.startToastTimer()
        app.tried(.open)
    }

    func sendToDesktop() {
        guard place == .front, !changingPlace else { return }
        changingPlace = true
        panel.makeFirstResponder(nil)
        list.closeMore()
        app.appearance.hide()
        if !query.isEmpty || showsArchive { showsArchive = false; setQuery("") }
        applyPlace(.desktop)
        panel.releaseKeyboard()
        panel.makeFirstResponder(nil)
        changingPlace = false
        app.tried(.back)
    }
    func windowDidResignKey(_ notification: Notification) {
        guard !changingPlace, !menuIsOpen else { return }
        if place == .front { leftFront = Date() }
        // The colour picker may have the keyboard. Which window has it is only known a moment later.
        if app.appearance.isOpen { DispatchQueue.main.async { [weak self] in self?.keyboardLeft() } } else { sendToDesktop() }
    }
    func keyboardLeft() { if !panel.isKeyWindow, !app.appearance.isPicking { sendToDesktop() } }
    func escape() { if app.appearance.isOpen { app.appearance.hide() } else { sendToDesktop() } }
    func refreshAppearanceButton() { look.isOn = app.appearance.isOpen }
    override func windowDidMove(_ notification: Notification) { super.windowDidMove(notification); if app.pad != nil, app.appearance.isOpen { app.appearance.place() } }
    override func setCollapsed(_ collapse: Bool) {
        if collapse, app.pad != nil { app.appearance.hide() }
        super.setCollapsed(collapse)
    }

    // MARK: Content

    func reload(fromTop: Bool = false, animated: Bool = false) {
        let book = app.book, rows: [PadRow], message: String
        if !searchTerms.isEmpty {
            rows = book.search(query).map { $0.archived != nil ? .archived($0.id) : $0.window != nil ? .pulledOut($0.id) : .note($0.id) }
            message = ""
            hint.stringValue = (rows.isEmpty ? "No matches" : rows.count == 1 ? "1 match" : "\(rows.count) matches")
        } else if showsArchive {
            rows = book.archive.map { .archived($0.id) }
            message = rows.isEmpty ? "The archive is empty." : ""
            hint.stringValue = "Archive"
        } else {
            rows = [.note(book.draft)] + book.onPad.map { .note($0.id) }
            message = ""
            hint.stringValue = ""
        }
        layoutContent()
        list.show(rows, message: message, fromTop: fromTop, animated: animated)
        refreshFooter(); refreshPill()
    }

    override func layoutContent() {
        guard list != nil else { return }
        let w = content.bounds.width, h = content.bounds.height, top: CGFloat = hint.stringValue.isEmpty ? 38 : 62
        search.frame = NSRect(x: 12, y: 2, width: w - 24 - 32, height: 34)
        look.frame = NSRect(x: w - 12 - 28, y: 5, width: 28, height: 28)
        hint.isHidden = hint.stringValue.isEmpty
        hint.frame = NSRect(x: 18, y: 42, width: w - 36, height: 18)
        footer.frame = NSRect(x: 0, y: h - 40, width: w, height: 40)
        let old = list.scroll.frame.size
        list.scroll.frame = NSRect(x: 0, y: top, width: w, height: max(0, h - 40 - top))
        if old != list.scroll.frame.size { list.place() }
    }

    override var notes: PadList? { list }
    override func placeNotes() { list?.place() }
    func refreshFooter() {
        footer.show(problem: app.problem ?? app.syncProblem, toast: app.toast?.text, canUndo: app.canUndoToast, archived: app.book.archiveCount, inArchive: showsArchive)
    }

    override var pill: (title: String, detail: String) {
        let notes = app.book.onPad
        return (notes.first?.title ?? "Pad", notes.count == 1 ? "1 note" : "\(notes.count) notes")
    }

    // MARK: The search line

    var searchTerms: [String] { NoteBook.terms(query) }
    var canFold: Bool { searchTerms.isEmpty }
    var hasNoteBackgrounds: Bool { true }

    private func setQuery(_ text: String) {
        query = text
        if !text.isEmpty { showsArchive = false }
        if search.field.stringValue != text { search.field.stringValue = text }
        search.refresh()
        reload(fromTop: true)
        // Said after a short pause, so that it does not interrupt what you type.
        countTimer?.invalidate()
        if !searchTerms.isEmpty { countTimer = .scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in if let self, !self.searchTerms.isEmpty { Voice.say(self.hint.stringValue, from: self.panel) } } }
    }
    /// Esc: first out of the search or the archive, then back to the desktop.
    func cancel() {
        if query.isEmpty && !showsArchive { return escape() }
        let wasArchive = showsArchive
        showsArchive = false; setQuery("")
        if wasArchive { list.focusRow(0) } else { focusSearch() }
    }
    /// The archive, with the first note in it ready for the keyboard.
    func openArchive() {
        toggleArchive()
        if !list.focusRow(0) { focusSearch() }
        Voice.say(!showsArchive ? "Notes" : app.book.archiveCount == 0 ? "The archive is empty" : "Archive, \(app.book.archiveCount == 1 ? "1 note" : "\(app.book.archiveCount) notes")", from: panel)
    }
    func focusSearch() {
        panel.makeFirstResponder(search.field)
        search.field.currentEditor()?.selectedRange = NSRange(location: (query as NSString).length, length: 0)
    }
    func toggleArchive() {
        showsArchive.toggle()
        setQuery("")
    }

    /// Puts the cursor in the empty note at the top, starting a fresh one if that is already in use.
    func newNote() {
        if app.book[app.book.draft]?.isBlank == false { app.keepDraft(app.book.draft) }
        if !query.isEmpty || showsArchive { showsArchive = false; setQuery("") }
        list.scrollToTop()
        focus(app.book.draft)
        list.welcome(app.book.draft)
    }
    func focus(_ id: String, atEnd: Bool = true) {
        guard let view = list.noteView(id) else { return }
        view.focus(atEnd: atEnd)
        view.scrollToVisible(view.bounds)
    }

    func controlTextDidChange(_ notification: Notification) { setQuery(search.field.stringValue) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)):
            list.focusRow(0)
        case #selector(NSResponder.cancelOperation(_:)):
            cancel()
        default: return false
        }
        return true
    }

    // MARK: Notes

    var focusedNote: String? { list?.focusedNote }
    func noteChangedHeight(_ view: NoteView) { list.place() }
    func noteLeave(_ view: NoteView, up: Bool) {
        list.step(from: view.id, up: up)
    }

    private func focusMoved() {
        guard list != nil else { return }
        search.refresh()
        list.noteViews.forEach { $0.focusMoved() }
        let now = focusedNote
        if now != lastFocused {
            let left = lastFocused
            lastFocused = now
            // Waits until the mouse button is up, so notes never move under a click or a selection.
            RunLoop.main.perform(inModes: [.default]) { [weak self] in
                guard let self else { return }
                if let left, self.focusedNote != left { self.app.leftNote(left) }
                self.list.place() // Long notes fold again, and the icons follow the cursor.
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }

    // MARK: Place

    override func placeChanged(_ place: Placement) {
        app.defaults.set(["display": place.display, "x": place.x, "top": place.top, "w": place.w, "h": place.h, "collapsed": place.collapsed], forKey: "place")
    }
    func restorePlace() {
        let saved = app.defaults.dictionary(forKey: "place"), n = { (key: String) in (saved?[key] as? NSNumber)?.doubleValue }
        restore(Placement(display: saved?["display"] as? String ?? "", x: n("x") ?? 40, top: n("top") ?? 64, w: n("w") ?? 360, h: n("h") ?? 520, collapsed: saved?["collapsed"] as? Bool ?? false))
    }
    func resetPlace() {
        app.defaults.removeObject(forKey: "place")
        setCollapsed(false)
        restorePlace()
        if let place = placement { placeChanged(place) }
    }
}

/// The search field with its magnifying glass and clear button.
final class SearchBox: NSView, Restyled {
    let field = SearchField()
    var onClear: (() -> Void)?
    private var clear: IconButton!

    init() {
        super.init(frame: .zero)
        field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none
        field.textColor = Look.text
        field.cell?.usesSingleLineMode = true; field.cell?.isScrollable = true; field.cell?.wraps = false
        restyle()
        field.setAccessibilityLabel("Search notes")
        clear = IconButton("Clear", .close) { [weak self] in self?.onClear?() }
        clear.isHidden = true
        addSubview(field); addSubview(clear)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    func restyle() {
        field.font = Look.face(15)
        field.placeholderAttributedString = NSAttributedString(string: "Search notes", attributes: [.font: Look.face(15), .foregroundColor: Look.soft(0.66)])
    }
    func refresh() { clear.isHidden = field.stringValue.isEmpty; needsDisplay = true }
    override func layout() {
        super.layout()
        field.frame = NSRect(x: 30, y: 8, width: bounds.width - 64, height: 19)
        clear.frame = NSRect(x: bounds.width - 30, y: 5, width: 24, height: 24)
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(field) }
    override func draw(_ dirtyRect: NSRect) {
        Look.wash.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
        if field.currentEditor() != nil {
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
            ring.lineWidth = 2; Look.ink(0.38).setStroke(); ring.stroke()
        }
        let glass = Icon.search.path
        glass.transform(using: AffineTransform(translationByX: 8, byY: 9))
        Look.ink(0.8).setStroke(); glass.stroke()
    }
}

/// The line under the notes: the archive, or a short message with Undo.
final class FooterView: NSView {
    var onArchive: (() -> Void)?, onUndo: (() -> Void)?
    private var archive: IconButton!, undo: WordButton!
    private let count = label(), message = label(color: Look.text)

    init() {
        super.init(frame: .zero)
        archive = IconButton("Archived notes", .archive) { [weak self] in self?.onArchive?() }
        undo = WordButton("Undo") { [weak self] in self?.onUndo?() }
        [archive, undo, count, message].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    var text: String { message.isHidden ? "" : message.stringValue }

    func show(problem: String?, toast: String?, canUndo: Bool, archived: Int, inArchive: Bool) {
        let text = toast ?? problem
        message.isHidden = text == nil; message.stringValue = text ?? ""; message.toolTip = text
        undo.isHidden = toast == nil || !canUndo
        archive.isHidden = text != nil; count.isHidden = text != nil || inArchive
        archive.icon = inArchive ? .back : .archive
        archive.rename(inArchive ? "Back to notes" : archived == 1 ? "1 archived note" : "\(archived) archived notes")
        count.stringValue = "\(archived)"
        if let text, text != lastSpoken { Voice.say(canUndo ? text + ". Command Z brings it back." : text, from: window) }
        lastSpoken = text
        needsLayout = true
    }
    private var lastSpoken: String?
    override func layout() {
        super.layout()
        archive.frame = NSRect(x: 14, y: 7, width: 28, height: 26)
        count.frame = NSRect(x: 45, y: 12, width: 60, height: 17)
        let room = undo.isHidden ? 40 : undo.frame.width + 34
        message.frame = NSRect(x: 18, y: 12, width: min(message.roomyWidth, bounds.width - room), height: 17)
        undo.frame.origin = NSPoint(x: message.frame.maxX + 2, y: 7)
    }
}
