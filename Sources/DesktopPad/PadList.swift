import AppKit

enum PadRow: Hashable {
    case note(String), archived(String), pulledOut(String)
    var id: String { switch self { case .note(let id), .archived(let id), .pulledOut(let id): return id } }
}

/// The scrolling stack of notes, with the icons that appear over the note you point at.
final class PadList: NSView {
    unowned let host: NoteHost
    let isWindow: Bool
    private let toolbar: NoteToolbar, grip = GripView(), dropLine = FlippedView(), message = label(size: 15)
    private(set) var rows: [PadRow] = []
    private var views: [PadRow: NSView] = [:]
    /// Only this many notes get a view; more appear while scrolling.
    private static let page = 30
    private var shown = PadList.page, hovered: String?, placed = false
    let scroll = PadScrollView()

    init(host: NoteHost, isWindow: Bool) {
        self.host = host; self.isWindow = isWindow
        toolbar = NoteToolbar(app: host.app, isWindow: isWindow)
        super.init(frame: .zero)
        scroll.documentView = self
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        dropLine.wantsLayer = true; dropLine.isHidden = true
        for v in [message, toolbar, grip, dropLine] { addSubview(v) }
        grip.isHidden = true; toolbar.isHidden = true
        grip.onDrag = { [weak self] in self?.reorder() }
        toolbar.onAct = { [weak self] in self?.updateToolbar() }
        toolbar.noteView = { [weak self] id in self?.views[.note(id)] as? NoteView }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    // MARK: Content

    func show(_ new: [PadRow], message text: String, fromTop: Bool = false, animated: Bool = false) {
        let before = animated ? views.compactMapValues { $0.layer?.position } : nil
        rows = new
        if fromTop { shown = Self.page }
        for case let note as NoteView in views.values { note.refresh() }
        message.stringValue = text
        message.isHidden = text.isEmpty
        place()
        if fromTop { scrollToTop() }
        if let before { slide(from: before) }
    }
    func scrollToTop() { scroll.contentView.scroll(to: .zero); scroll.reflectScrolledClipView(scroll.contentView) }

    // MARK: Motion

    /// Notes glide from where they were, and new ones fade in. Only the picture moves: typing and clicking work at once.
    private func slide(from before: [PadRow: CGPoint]) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        for (row, view) in views {
            guard let layer = view.layer else { continue }
            if let old = before[row] {
                if old.y != layer.position.y { animate(layer, "position.y", from: old.y - layer.position.y, to: 0, additive: true) }
            } else { animate(layer, "opacity", from: 0, to: 1) }
        }
    }
    private func animate(_ layer: CALayer, _ key: String, from: CGFloat, to: CGFloat, additive: Bool = false) {
        let a = CABasicAnimation(keyPath: key)
        a.fromValue = from; a.toValue = to; a.isAdditive = additive
        a.duration = 0.22; a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(a, forKey: key)
    }
    /// The empty note opens up as the pad comes forward.
    func welcome(_ id: String) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let view = views[.note(id)], let layer = view.layer, layer.animationKeys()?.isEmpty ?? true else { return }
        animate(layer, "opacity", from: 0, to: 1)
    }

    /// Lays out the visible rows, creating and removing views as needed.
    func place() {
        let width = scroll.contentSize.width
        guard width > 40 else { return }
        let current = Array(rows.prefix(shown)), keep = Set(current)
        for (row, view) in views where !keep.contains(row) { view.removeFromSuperview(); views[row] = nil }
        var y = max(14, 26 - Look.gap), before = false
        for (i, row) in current.enumerated() {
            let view = views[row] ?? make(row)
            if views[row] == nil, let view { views[row] = view; addSubview(view, positioned: .below, relativeTo: toolbar) }
            let w = width - 2 * Look.outer, h: CGFloat
            // Notes with a background stand apart; the others share a thin line.
            let isBox = (view as? NoteView)?.hasBackground ?? (Look.isCards && !isWindow), rule = i > 0 && !isBox && !before
            if i > 0, isBox || before, row != current[0], !(i == 1 && current[0].id == host.app.book.draft) { y += Look.isCards ? 8 : 6 }
            before = isBox
            switch view {
            case let note as NoteView: note.showsRule = rule; h = note.height(for: w)
            case let quiet as QuietRow: quiet.showsRule = rule; h = quiet.height(for: w)
            default: continue
            }
            view?.frame = NSRect(x: Look.outer, y: y, width: w, height: h)
            y += h
        }
        message.frame = NSRect(x: Look.outer + Look.inner, y: y + Look.gap, width: width - 40, height: 22)
        if !message.isHidden { y += 46 }
        setFrameSize(NSSize(width: width, height: max(y + 8, scroll.contentSize.height)))
        updateToolbar()
    }

    private func make(_ row: PadRow) -> NSView? {
        guard let note = host.app.book[row.id] else { return nil }
        let app = host.app, id = row.id
        switch row {
        case .note: return NoteView(note, host: host)
        case .archived:
            return QuietRow(QuietRow.preview(note), detail: note.archivedByPad ? "Untouched since \(QuietRow.day(note.edited))" : "Archived \(QuietRow.day(note.archived!))",
                            action: "Restore", run: { app.restore(id) }, delete: { app.delete(id) }, id: id, list: self)
        case .pulledOut:
            return QuietRow(note.title, detail: "Pulled out", action: "Show", run: { app.reveal(id) }, delete: nil, id: id, list: self)
        }
    }

    @objc private func scrolled() {
        let visible = scroll.contentView.bounds
        if visible.maxY > frame.height - 500, shown < rows.count { shown += Self.page; place() }
        if let window, !PadPanel.isQuiet { hover(convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }

    func noteView(_ id: String) -> NoteView? {
        if let i = rows.firstIndex(of: .note(id)), i >= shown { shown = i + Self.page; place() }
        return views[.note(id)] as? NoteView
    }
    var noteViews: [NoteView] { rows.prefix(shown).compactMap { views[$0] as? NoteView } }
    var focusedNote: String? { noteViews.first { $0.isFocused }?.id }

    // MARK: Keyboard

    /// Puts the cursor in this note, or selects an archived one.
    @discardableResult func focusRow(_ i: Int, atEnd: Bool = false) -> Bool {
        guard rows.indices.contains(i) else { return false }
        if i >= shown { shown = i + Self.page; place() }
        guard let view = views[rows[i]] else { return false }
        if let note = view as? NoteView { note.focus(atEnd: atEnd) } else { window?.makeFirstResponder(view) }
        view.scrollToVisible(view.bounds)
        return true
    }
    /// Goes to the next note, or from the first one up to the search line.
    func step(from id: String, up: Bool) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        if !focusRow(up ? i - 1 : i + 1, atEnd: up), up { (host as? PadController)?.focusSearch() }
    }
    /// For actions that take a note away: the cursor goes to the one that comes next.
    func after(_ id: String, _ act: () -> Void) {
        let i = rows.firstIndex { $0.id == id } ?? 0
        act()
        guard !isWindow else { return }
        if !focusRow(min(i, rows.count - 1)) { (host as? PadController)?.focusSearch() }
    }

    /// The notes this one can change places with, itself included.
    private func group(of id: String) -> [String] {
        guard !isWindow, host.searchTerms.isEmpty, id != host.app.book.draft, let note = host.app.book[id], rows.contains(.note(id)) else { return [] }
        return host.app.book.onPad.filter { $0.pinned == note.pinned }.map(\.id)
    }
    func canMove(_ id: String, up: Bool) -> Bool { let g = group(of: id); return g.count > 1 && id != (up ? g.first : g.last) }
    func move(_ id: String, up: Bool) {
        let g = group(of: id)
        guard let i = g.firstIndex(of: id), canMove(id, up: up) else { return }
        host.app.book.move(id, to: up ? i - 1 : i + 1)
        host.app.refresh()
        if let view = noteView(id) { view.scrollToVisible(view.bounds) }
        Voice.say("\(up ? i : i + 2) of \(g.count)")
    }

    // MARK: VoiceOver

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityLabel() -> String? { isWindow ? "Note" : (host as? PadController)?.showsArchive == true ? "Archived notes" : host.searchTerms.isEmpty ? "Notes" : "Found notes" }
    /// From top to bottom, with the icons right after their note.
    override func accessibilityChildren() -> [Any]? {
        var all: [NSView] = message.isHidden ? [] : [message]
        for row in rows.prefix(shown) { if let v = views[row] { all.append(v); if !toolbar.isHidden, toolbar.target == row.id { all.append(toolbar) } } }
        return NSAccessibility.unignoredChildren(from: all)
    }

    // MARK: Icons

    override func mouseMoved(with event: NSEvent) { if !PadPanel.ignoresMouse() { hover(convert(event.locationInWindow, from: nil)) } }
    override func mouseEntered(with event: NSEvent) { if !PadPanel.ignoresMouse() { hover(convert(event.locationInWindow, from: nil)) } }
    override func mouseExited(with event: NSEvent) { if !PadPanel.ignoresMouse() { hovered = nil; updateToolbar() } }
    /// A click on empty space ends editing.
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(nil) }

    func hover(_ point: NSPoint) {
        guard scroll.contentView.bounds.contains(point) else { hovered = nil; return updateToolbar() }
        // The icons reach over the note above, so they count as part of their own note.
        if !toolbar.isHidden, toolbar.frame.contains(point) { return }
        hovered = noteViews.first { $0.frame.contains(point) }?.id
        updateToolbar()
    }

    func updateToolbar() {
        let id = hovered.flatMap { views[.note($0)] == nil ? nil : $0 } ?? focusedNote
        guard let id, let view = views[.note(id)] as? NoteView else { toolbar.isHidden = true; toolbar.target = nil; grip.isHidden = true; return }
        toolbar.target = id
        let size = toolbar.fit(maxWidth: view.frame.width - 16)
        toolbar.frame = NSRect(x: view.frame.maxX - 8 - size.width, y: max(0, view.frame.minY - 26 + Look.gap), width: size.width, height: size.height)
        toolbar.isHidden = false
        toolbar.paper = Look.solid(behind: view)
        toolbar.appearance = view.appearance; grip.appearance = view.appearance
        let draft = host.app.book.draft, group = noteViews.filter { $0.id != draft && host.app.book[$0.id]?.pinned == host.app.book[id]?.pinned }
        grip.isHidden = isWindow || id == draft || !host.searchTerms.isEmpty || group.count < 2
        grip.frame = NSRect(x: 3, y: view.frame.minY + Look.gap + (Look.line - 22) / 2, width: 14, height: 22)
    }
    func closeMore() { toolbar.isOpen = false; hovered = nil; updateToolbar() }

    // MARK: Moving a note up or down

    private func reorder() {
        guard let id = toolbar.target, let window, let dragged = views[.note(id)] as? NoteView, let note = host.app.book[id] else { return }
        let others = noteViews.filter { $0.id != id && $0.id != host.app.book.draft && host.app.book[$0.id]?.pinned == note.pinned }
        guard !others.isEmpty else { return }
        dragged.alphaValue = 0.45
        toolbar.isHidden = true
        var index: Int?
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if event.type == .leftMouseUp { break }
            autoscroll(with: event)
            let y = convert(event.locationInWindow, from: nil).y, i = others.firstIndex { $0.frame.midY > y } ?? others.count
            index = i
            let line = i < others.count ? others[i].frame.minY : others[i - 1].frame.maxY
            dropLine.frame = NSRect(x: Look.outer, y: line - 1, width: frame.width - 2 * Look.outer, height: 2)
            effectiveAppearance.performAsCurrentDrawingAppearance { dropLine.layer?.backgroundColor = Look.ink(0.7).cgColor }
            dropLine.isHidden = false
        }
        dropLine.isHidden = true
        dragged.alphaValue = 1
        if let index { host.app.book.move(id, to: index); host.app.refresh() }
    }
}

/// The dots beside a note that you drag to move it.
final class GripView: NSView {
    var onDrag: (() -> Void)?
    init() {
        super.init(frame: .zero)
        toolTip = "Drag to move"
        // VoiceOver offers Move Up and Move Down on the note instead.
        setAccessibilityElement(false); setAccessibilityLabel("Drag to move")
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) { onDrag?() }
    override func draw(_ dirtyRect: NSRect) {
        Look.ink(0.4).setFill()
        for x in [4.0, 8.5] { for y in [5.0, 10.0, 15.0] { NSBezierPath(ovalIn: NSRect(x: x, y: y, width: 2.2, height: 2.2)).fill() } }
    }
}

/// Gives a note one of the colours.
final class ColourDot: DrawnButton {
    let colour: NoteColour?
    var isOn = false { didSet { needsDisplay = true; setAccessibilityValue(isOn ? "on" : "off") } }
    private let run: () -> Void
    init(_ colour: NoteColour?, _ run: @escaping () -> Void) {
        self.colour = colour; self.run = run
        super.init(frame: NSRect(x: 0, y: 0, width: 28, height: 26))
        title = ""; isBordered = false; target = self; action = #selector(go)
        let name = colour?.name ?? "Paper colour"
        toolTip = name; setAccessibilityLabel(name)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func go() { run() }
    override func draw(_ dirtyRect: NSRect) {
        let dot = NSBezierPath(ovalIn: NSRect(x: 6, y: 5, width: 16, height: 16))
        (colour?.rgb.colour ?? Look.paper).setFill(); dot.fill()
        Look.ink(0.45).setStroke(); dot.stroke()
        guard isOn else { return }
        let ring = NSBezierPath(ovalIn: NSRect(x: 3, y: 2, width: 22, height: 22)); ring.lineWidth = 2
        Look.ink(0.88).setStroke(); ring.stroke()
    }
}

/// Icons for one note. Three are always there; "More" adds the rest to the left.
final class NoteToolbar: NSView {
    private unowned let app: AppModel
    private let isWindow: Bool
    var target: String? { didSet { if target != oldValue { isOpen = false }; pin.isOn = target.flatMap { app.book[$0] }?.pinned ?? false; pin.rename(pin.isOn ? "Unpin" : "Pin to top") } }
    var isOpen = false { didSet { more.isOn = isOpen } }
    var onAct: (() -> Void)?
    /// The colour of the note underneath.
    var paper = Look.paper { didSet { needsDisplay = true } }
    var noteView: ((String) -> NoteView?)?
    private var dots: [ColourDot] = []
    private var extra: [IconButton] = [], always: [IconButton] = []
    private var pin: IconButton!, more: IconButton!

    init(app: AppModel, isWindow: Bool) {
        self.app = app; self.isWindow = isWindow
        super.init(frame: .zero)
        let act = { [weak self] (name: String, icon: Icon, run: @escaping (AppModel, String, NoteView) -> Void) in
            IconButton(name, icon) {
                guard let self, let id = self.target, let view = self.noteView?(id) else { return }
                self.isOpen = false
                run(self.app, id, view)
                self.onAct?()
            }
        }
        extra = [act("Checklist", .checklist) { $2.addChecklist() }, act("Table", .table) { $2.addTable() }, act("Code", .code) { $2.addCode() }, act("Markdown", .markdown) { $2.toggleSource() },
                 act("Archive", .archive) { app, id, _ in app.archive(id) }, act("Delete", .delete) { app, id, _ in app.delete(id) }]
        pin = act("Pin to top", .pin) { app, id, _ in app.pin(id) }
        more = IconButton("More", .more) { [weak self] in self?.isOpen.toggle(); self?.onAct?() }
        always = isWindow ? [more] : [pin, act("Pull out", .pullOut) { app, id, _ in app.pullOut(id) }, more]
        dots = [ColourDot(nil) { [weak self] in self?.pick(nil) }] + NoteColour.allCases.map { c in ColourDot(c) { [weak self] in self?.pick(c) } }
        (dots + extra + always).forEach(addSubview)
        setAccessibilityElement(true); setAccessibilityRole(.toolbar); setAccessibilityLabel("Icons for this note")
    }
    private func pick(_ colour: NoteColour?) { if let id = target { app.setColour(id, colour); onAct?() } }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func mouseDown(with event: NSEvent) {}

    func fit(maxWidth: CGFloat) -> NSSize {
        // An empty new note offers what it can start with; the rest appears once there is something in it.
        let isEmpty = target == app.book.draft && app.book[app.book.draft]?.isBlank == true
        let buttons: [NSView] = isEmpty ? Array(extra.prefix(3)) : (isOpen ? (Look.coloursNotes ? dots : []) + extra : []) + always
        let colour = target.flatMap { app.book[$0]?.colour }
        dots.forEach { $0.isOn = $0.colour == colour }
        for b in dots + extra + always { b.isHidden = !buttons.contains(b) }
        let perRow = max(1, min(buttons.count, Int(maxWidth / 28))), lines = (buttons.count + perRow - 1) / perRow
        // Fill from the bottom right, so the three fixed icons never move when the rest open.
        for (i, b) in buttons.reversed().enumerated() {
            b.frame.origin = NSPoint(x: CGFloat(perRow - 1 - i % perRow) * 28, y: CGFloat(i / perRow) * 26)
        }
        needsDisplay = true
        return NSSize(width: CGFloat(perRow) * 28, height: CGFloat(lines) * 26)
    }
    override func draw(_ dirtyRect: NSRect) {
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        paper.setFill(); p.fill()
        Look.ink(0.18).setStroke(); p.stroke()
    }
}

/// An archived or pulled-out note in the list: text you can read and copy, with one action.
/// With the keyboard: Return for the action, Delete to delete, Space to show all of it.
final class QuietRow: NSView, Restyled {
    private let id: String, act: () -> Void, remove: (() -> Void)?
    private weak var list: PadList?
    private let text: NSTextField, detail: NSTextField, action: WordButton
    private var deleteButton: IconButton?, unfold: IconButton!
    private var isLong = false, open = false
    var showsRule = false { didSet { needsDisplay = true } }

    init(_ preview: String, detail: String, action: String, run: @escaping () -> Void, delete: (() -> Void)?, id: String, list: PadList) {
        self.id = id; self.list = list; act = run; remove = delete
        text = NSTextField(wrappingLabelWithString: preview)
        self.detail = label(detail); self.action = WordButton(action, run)
        super.init(frame: .zero)
        text.textColor = Look.text; text.isSelectable = true
        restyle()
        unfold = IconButton("Show all", .unfold) { [weak self] in self?.toggle() }
        [text, self.detail, self.action, unfold].forEach(addSubview)
        if let delete { let b = IconButton("Delete", .delete, delete); deleteButton = b; addSubview(b) }
        setAccessibilityElement(true); setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    private func toggle() { open.toggle(); list?.place() }

    // MARK: Keyboard and VoiceOver

    /// A click still ends editing, as it does everywhere on the pad.
    override var acceptsFirstResponder: Bool { NSApp.currentEvent?.type != .leftMouseDown }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }
    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return super.keyDown(with: event) }
        let shift = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 125: list?.step(from: id, up: false)
        case 126: list?.step(from: id, up: true)
        case 48: list?.step(from: id, up: shift)
        case 36, 76: if remove == nil { act() } else { list?.after(id, act) } // "Show" goes to another window.
        case 51, 117: if let remove { list?.after(id, remove) }
        case 49, 123, 124: if isLong { toggle() }
        default: super.keyDown(with: event)
        }
    }
    override func accessibilityLabel() -> String? { list?.host.app.book[id]?.title }
    override func accessibilityValue() -> Any? { detail.stringValue }
    override func accessibilityHelp() -> String? { "Return: \(action.title)" + (remove == nil ? "" : ", Delete: delete") }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        var all = [NSAccessibilityCustomAction(name: action.title) { [weak self] in self?.act(); return true }]
        if let remove { all.append(NSAccessibilityCustomAction(name: "Delete") { remove(); return true }) }
        return all
    }

    func restyle() { text.font = Look.font }

    static func preview(_ note: Note) -> String {
        Markdown.split(note.body).flatMap { segment -> [String] in
            switch segment {
            case .image: return ["Image"]
            case .table(let source): return (Table(source: source)?.rows ?? []).filter { !Table.isBlank($0) }.map { $0.map(Markdown.plain).joined(separator: "   ") }
            case .code(_, let code): return code.components(separatedBy: "\n")
            case .text(let text):
                return text.components(separatedBy: "\n").map { line in
                    let plain = Markdown.plain(line)
                    switch Markdown.prefix(of: line)?.kind {
                    case .check(let done)?: return (done ? "✓ " : "○ ") + plain
                    case .bullet?: return "• " + plain
                    default: return plain
                    }
                }
            }
        }.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    private static let days: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB"); f.dateStyle = .medium; f.timeStyle = .none; f.doesRelativeDateFormatting = true
        return f
    }()
    static func day(_ date: Date) -> String {
        let s = days.string(from: date)
        return ["Today", "Yesterday"].contains(s) ? s.lowercased() : s
    }

    func height(for width: CGFloat) -> CGFloat {
        let inner = width - 2 * Look.inner
        text.maximumNumberOfLines = 0
        let full = text.sizeThatFits(NSSize(width: inner, height: .greatestFiniteMagnitude)).height.rounded(.up), short = (4 * text.font!.boundingRectForFont.height).rounded(.up)
        isLong = full > short + 20
        text.maximumNumberOfLines = isLong && !open ? 4 : 0
        let h = isLong && !open ? short : full
        text.frame = NSRect(x: Look.inner - 2, y: Look.gap, width: inner + 4, height: h)
        let y = Look.gap + h + 3
        action.frame.origin = NSPoint(x: width - Look.inner - action.frame.width + 8, y: y)
        var x = action.frame.minX
        if let b = deleteButton { x -= 30; b.frame.origin = NSPoint(x: x, y: y) }
        unfold.isHidden = !isLong
        unfold.icon = open ? .fold : .unfold; unfold.rename(open ? "Show less" : "Show all")
        if isLong { x -= 30; unfold.frame.origin = NSPoint(x: x, y: y) }
        detail.frame = NSRect(x: Look.inner - 2, y: y + 5, width: x - Look.inner - 4, height: 17)
        return y + 26 + Look.gap - 4
    }
    override func draw(_ dirtyRect: NSRect) {
        if Look.isCards { Look.box.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill() }
        if showsRule { Look.faint.setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill() }
        if window?.firstResponder === self {
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 2), xRadius: 9, yRadius: 9)
            ring.lineWidth = 2; Look.ink(0.62).setStroke(); ring.stroke()
        }
    }
}
