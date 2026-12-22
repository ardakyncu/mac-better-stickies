import AppKit

/// Whatever shows notes: the pad, or the window of a pulled-out note.
protocol NoteHost: AnyObject {
    var app: AppModel { get }
    var searchTerms: [String] { get }
    var canFold: Bool { get }
    /// True on the pad, where each note may have a background of its own.
    var hasNoteBackgrounds: Bool { get }
    func noteChangedHeight(_ view: NoteView)
    func noteLeave(_ view: NoteView, up: Bool)
    func escape()
}

/// Undo steps for one note. They outlive its view, so scrolling or searching does not lose them.
final class NoteHistory {
    struct Step { var body: String; var part: Int; var range: NSRange; var cell: TablePart.Cell? }
    private(set) var past: [Step] = [], future: [Step] = []
    private var lastKind = "", lastTime = Date.distantPast

    /// Quick typing of the same kind becomes one step.
    func record(_ step: Step, kind: String) {
        let now = Date()
        defer { lastKind = kind; lastTime = now }
        future = []
        if kind == lastKind, kind != "other", now.timeIntervalSince(lastTime) < 1.5 { return }
        past.append(step)
        if past.count > 200 { past.removeFirst() }
    }
    func step(redo: Bool, current: Step) -> Step? {
        lastKind = ""
        guard let step = redo ? future.popLast() : past.popLast() else { return nil }
        if redo { past.append(current) } else { future.append(current) }
        return step
    }
}

protocol PartView: Restyled {
    var segment: Segment { get }
    var text: PadTextView? { get }
    func height(for width: CGFloat) -> CGFloat
}

/// Text with formatting, checklists and lists, or plain Markdown source.
final class TextPart: NSView, PartView {
    let view: PadTextView
    private(set) var marks: [TextStyler.Mark] = []
    private var boxes: [CheckBox] = []
    private var active: NSRange?
    var terms: [String] = [] { didSet { if terms != oldValue { restyle() } } }
    var placeholder = "" { didSet { needsDisplay = true } }
    var onHeight: (() -> Void)?

    init(_ text: String, source: Bool, owner: PadTextOwner) {
        view = PadTextView.make(source ? .source : .note, owner: owner)
        super.init(frame: .zero)
        view.string = text
        addSubview(view)
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }

    var segment: Segment { .text(view.string) }
    var text: PadTextView? { view }
    override var isFlipped: Bool { true }

    func restyle() {
        guard let storage = view.textStorage, !view.hasMarkedText() else { return }
        if view.mode == .source {
            let plain: [NSAttributedString.Key: Any] = [.font: Look.mono, .foregroundColor: Look.text, .paragraphStyle: TextStyler.paragraph(line: Look.line - 2)]
            storage.setAttributes(plain, range: NSRange(location: 0, length: storage.length))
            view.typingAttributes = plain
        } else {
            active = activeRange()
            marks = TextStyler.style(storage, active: active, terms: terms)
            view.typingAttributes = TextStyler.base
        }
        needsLayout = true; needsDisplay = true
    }

    private func activeRange() -> NSRange? {
        guard view.window?.firstResponder === view else { return nil }
        let r = view.selectedRange()
        return NSUnionRange(view.lineRange(at: r.location), view.lineRange(at: NSMaxRange(r)))
    }
    /// Shows the symbols on the line that now has the cursor, and hides them on the others.
    func cursorMoved() {
        if view.mode == .note, activeRange() != active { restyle(); onHeight?() }
    }

    func height(for width: CGFloat) -> CGFloat {
        if view.frame.width != width {
            view.setFrameSize(NSSize(width: width, height: view.frame.height))
            view.textContainer?.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        }
        let line = view.mode == .source ? Look.line - 2 : Look.line
        guard let layout = view.textLayoutManager else { return line }
        layout.ensureLayout(for: layout.documentRange)
        var bottom = layout.usageBoundsForTextContainer.maxY
        layout.enumerateTextLayoutFragments(from: layout.documentRange.endLocation, options: [.reverse, .ensuresLayout, .ensuresExtraLineFragment]) {
            bottom = max(bottom, $0.layoutFragmentFrame.maxY); return false
        }
        let h = max(line, bottom.rounded(.up))
        if view.frame.height != h { view.setFrameSize(NSSize(width: width, height: h)) }
        return h
    }

    /// The frame of the first row of a line, after wrapping.
    private func firstRow(of line: NSRange) -> (top: CGFloat, height: CGFloat, whole: CGFloat)? {
        guard let layout = view.textLayoutManager, let at = layout.location(layout.documentRange.location, offsetBy: line.location),
              let f = layout.textLayoutFragment(for: at) else { return nil }
        let row = f.textLineFragments.first?.typographicBounds.height ?? Look.line
        return (f.layoutFragmentFrame.minY, row > 1 ? row : Look.line, f.layoutFragmentFrame.height)
    }

    override func layout() {
        super.layout()
        let checks = marks.filter { if case .check = $0.kind { return true } else { return false } }
        while boxes.count > checks.count { boxes.removeLast().removeFromSuperview() }
        while boxes.count < checks.count { let b = CheckBox(); boxes.append(b); addSubview(b) }
        for (box, mark) in zip(boxes, checks) {
            guard case .check(let done) = mark.kind, let row = firstRow(of: mark.line) else { continue }
            let name = view.ns.substring(with: NSRange(location: NSMaxRange(mark.prefix), length: mark.line.length - mark.prefix.length))
            box.frame = NSRect(x: CGFloat(mark.depth) * 22 - 3, y: (row.top + Look.line - 15 - Look.size * 0.35).rounded(), width: 24, height: 24)
            box.set(done: done, name: Markdown.plain(name)) { [weak self] in self?.toggle(mark, done) }
        }
        needsDisplay = true
    }

    private func toggle(_ mark: TextStyler.Mark, _ done: Bool) {
        let box = view.ns.range(of: "[", range: mark.prefix)
        guard box.location != NSNotFound else { return }
        view.replace(NSRange(location: box.location + 1, length: 1), done ? " " : "x", select: view.selectedRange())
    }

    private var markAtCursor: (TextStyler.Mark, Bool)? {
        guard view.mode == .note else { return nil }
        let line = view.lineRange(at: view.caret)
        for m in marks where m.line.location == line.location { if case .check(let done) = m.kind { return (m, done) } }
        return nil
    }
    var tickAtCursor: Bool? { markAtCursor?.1 }
    func tick() { if let (mark, done) = markAtCursor { toggle(mark, done) } }

    /// Writing lines under every row of text.
    private func drawLines(_ dirtyRect: NSRect) {
        Look.ink(0.2).setFill()
        let rule = { (y: CGFloat) in NSRect(x: 0, y: y.rounded() - 1, width: self.bounds.width, height: 1).fill() }
        guard !view.string.isEmpty, let layout = view.textLayoutManager else { return rule(Look.line) }
        let start = layout.textLayoutFragment(for: CGPoint(x: 0, y: max(0, dirtyRect.minY)))?.rangeInElement.location ?? layout.documentRange.location
        layout.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout, .ensuresExtraLineFragment]) { f in
            let frame = f.layoutFragmentFrame
            for row in f.textLineFragments.dropLast() { rule(frame.minY + row.typographicBounds.maxY) }
            rule(frame.maxY)
            return frame.maxY < dirtyRect.maxY
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if Look.theme.style == .lined, view.mode == .note { drawLines(dirtyRect) }
        for mark in marks {
            guard let row = firstRow(of: mark.line) else { continue }
            switch mark.kind {
            case .bullet:
                Look.ink(0.8).setFill()
                NSBezierPath(ovalIn: NSRect(x: CGFloat(mark.depth) * 18 + 4, y: row.top + Look.line / 2, width: 5, height: 5)).fill()
            case .quote:
                Look.ink(0.3).setFill()
                NSRect(x: 2, y: row.top, width: 3, height: max(row.whole, Look.line)).fill()
            case .check: break
            }
        }
        if view.string.isEmpty, !placeholder.isEmpty {
            var look = TextStyler.base
            look[.foregroundColor] = Look.soft(0.6)
            (placeholder as NSString).draw(with: NSRect(x: 0, y: Look.nudge(Look.font), width: bounds.width, height: Look.line), options: [.usesLineFragmentOrigin], attributes: look)
        }
    }
}

final class CheckBox: DrawnButton {
    private var done = false, run: (() -> Void)?
    init() {
        super.init(frame: .zero)
        setButtonType(.toggle); isBordered = false; title = ""; target = self; action = #selector(go)
        setAccessibilityRole(.checkBox)
    }
    required init?(coder: NSCoder) { fatalError() }
    func set(done: Bool, name: String, _ run: @escaping () -> Void) {
        self.done = done; self.run = run; state = done ? .on : .off
        setAccessibilityLabel(name.isEmpty ? "Checklist item" : name)
        needsDisplay = true
    }
    @objc private func go() { run?() }
    override var isFlipped: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func draw(_ dirtyRect: NSRect) {
        let box = NSRect(x: 3.75, y: 3.75, width: 15.5, height: 15.5), p = NSBezierPath(roundedRect: box, xRadius: 4.5, yRadius: 4.5)
        if isHighlighted { Look.ink(0.12).setFill(); p.fill() }
        p.lineWidth = 1.5; Look.ink(0.62).setStroke(); p.stroke()
        guard done else { return }
        let tick = NSBezierPath()
        tick.move(to: NSPoint(x: 7.8, y: 11.8)); tick.line(to: NSPoint(x: 10.4, y: 14.4)); tick.line(to: NSPoint(x: 15.4, y: 8.7))
        tick.lineWidth = 2; tick.lineCapStyle = .round; tick.lineJoinStyle = .round
        Look.text.setStroke(); tick.stroke()
    }
}

/// Scrolls sideways only, so the pad still scrolls when the pointer is over code.
final class SidewaysScrollView: NSScrollView {
    override var scrollerStyle: NSScroller.Style { get { .overlay } set { super.scrollerStyle = .overlay } }
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) { super.scrollWheel(with: event) } else { nextResponder?.scrollWheel(with: event) }
    }
}

final class CodePart: NSView, PartView {
    let view: PadTextView
    private let language: String, scroll = SidewaysScrollView(), copyButton: IconButton
    private static var attributes: [NSAttributedString.Key: Any] { [.font: Look.mono, .foregroundColor: Look.text, .paragraphStyle: TextStyler.paragraph(line: Look.codeLine)] }

    init(language: String, _ code: String, owner: PadTextOwner, copy: @escaping (String) -> Void) {
        self.language = language
        let view = PadTextView.make(.code, owner: owner)
        self.view = view
        copyButton = IconButton("Copy code", .copy) { copy(view.string) }
        super.init(frame: .zero)
        view.string = code
        view.textContainer?.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        scroll.drawsBackground = false; scroll.hasHorizontalScroller = true; scroll.autohidesScrollers = true; scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = .none
        scroll.documentView = view
        addSubview(scroll); addSubview(copyButton)
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }

    var segment: Segment { .code(language: language, view.string) }
    var text: PadTextView? { view }
    override var isFlipped: Bool { true }

    func restyle() {
        view.textStorage?.setAttributes(Self.attributes, range: NSRange(location: 0, length: view.ns.length))
        view.typingAttributes = Self.attributes
        needsDisplay = true
    }

    func height(for width: CGFloat) -> CGFloat {
        let lines = view.string.components(separatedBy: "\n").count, inner = CGFloat(lines) * Look.codeLine, room = width - 11 - 36
        view.textLayoutManager?.ensureLayout(for: view.textLayoutManager!.documentRange)
        let long = (view.textLayoutManager?.usageBoundsForTextContainer.maxX ?? 0).rounded(.up) + 4
        view.setFrameSize(NSSize(width: max(room, long), height: inner))
        scroll.frame = NSRect(x: 11, y: 9, width: room, height: inner)
        copyButton.frame.origin = NSPoint(x: width - 32, y: 5)
        return inner + 18
    }

    override func draw(_ dirtyRect: NSRect) {
        Look.box.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        if view.string.isEmpty { ("Code" as NSString).draw(at: NSPoint(x: 11, y: 10), withAttributes: [.font: Look.mono, .foregroundColor: Look.soft(0.6)]) }
    }
}

final class ImagePart: NSView, PartView {
    private let alt: String, file: String, source: URL, removeButton: IconButton
    private(set) var remove: () -> Void = {}
    private var image: NSImage?
    init(alt: String, file: String, folder: URL, remove: @escaping (ImagePart) -> Void) {
        self.alt = alt; self.file = file
        source = folder.appendingPathComponent(file)
        image = NSImage(contentsOf: source)
        var run: () -> Void = {}
        removeButton = IconButton("Remove image", .delete) { run() }
        super.init(frame: .zero)
        run = { [weak self] in if let self { remove(self) } }
        self.remove = run
        removeButton.isHidden = true
        addSubview(removeButton)
        setAccessibilityElement(true); setAccessibilityRole(.image)
        setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Remove Image") { run(); return true }])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityLabel() -> String? { image == nil ? "Image not found" : alt.isEmpty ? "Image" : alt }
    var segment: Segment { .image(alt: alt, file: file) }
    var text: PadTextView? { nil }
    override var isFlipped: Bool { true }
    override func mouseEntered(with event: NSEvent) { removeButton.isHidden = false; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { removeButton.isHidden = true; needsDisplay = true }

    /// Tries again when the image was not there yet. It may arrive later than its note.
    func look() {
        guard image == nil, let found = NSImage(contentsOf: source) else { return }
        image = found; needsDisplay = true
    }

    private func fitted(_ width: CGFloat) -> NSSize {
        guard let size = image?.size, size.width > 0, size.height > 0 else { return NSSize(width: width, height: 44) }
        let scale = min(1, width / size.width, 300 / size.height)
        return NSSize(width: (size.width * scale).rounded(), height: max(30, (size.height * scale).rounded()))
    }
    func restyle() {}
    func height(for width: CGFloat) -> CGFloat {
        let size = fitted(width)
        removeButton.frame.origin = NSPoint(x: max(2, size.width - 32), y: 4)
        return size.height
    }
    override func draw(_ dirtyRect: NSRect) {
        let r = NSRect(origin: .zero, size: fitted(bounds.width)), p = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        guard let image else {
            Look.wash.setFill(); p.fill()
            ("Image not found" as NSString).draw(at: NSPoint(x: 12, y: 13), withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: Look.quiet])
            return
        }
        NSGraphicsContext.saveGraphicsState(); p.addClip()
        image.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        NSGraphicsContext.restoreGraphicsState()
        if !removeButton.isHidden { Look.solid(behind: self).setFill(); NSBezierPath(roundedRect: removeButton.frame, xRadius: 6, yRadius: 6).fill() }
    }
}

/// One editable note.
final class NoteView: NSView, PadTextOwner, Restyled {
    let id: String
    unowned let host: NoteHost
    private var parts: [PartView] = []
    private let clip = FlippedView(), foldButton: IconButton
    private(set) var isSource = false
    private var sourceBar: [NSView] = []
    private var unfolded = false, folded = false, loading = false, editing = false
    private var app: AppModel { host.app }
    var showsRule = false { didSet { needsDisplay = true } }
    private static var foldedHeight: CGFloat { 11 * Look.line }
    /// Extra room on both sides, so that outlines and table cells are not cut off.
    private static let room: CGFloat = 8
    /// The new note keeps the same height while it is empty, so opening the pad moves nothing.
    private static var draftHeight: CGFloat { Look.line + 2 * Look.gap + 30 }
    private var isDraft: Bool { app.book.draft == id }

    init(_ note: Note, host: NoteHost) {
        id = note.id; self.host = host
        var run: () -> Void = {}
        foldButton = IconButton("Show all", .unfold) { run() }
        super.init(frame: .zero)
        run = { [weak self] in self?.toggleFold() }
        clip.clipsToBounds = true
        addSubview(clip); addSubview(foldButton)
        setAccessibilityElement(true); setAccessibilityRole(.group)
        load(note.body)
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func accessibilityLabel() -> String? { app.book[id]?.title }
    override func accessibilityValue() -> Any? { app.book[id]?.pinned == true ? "Pinned" : nil }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let list = superview as? PadList else { return nil }
        return app.noteCommands(self, list).flatMap { $0 }.filter(\.isSpoken).map { c in NSAccessibilityCustomAction(name: c.title) { c.run(); return true } }
    }

    /// This note's own colour, unless its whole window already has it.
    var tint: NoteColour? { host.hasNoteBackgrounds && Look.coloursNotes ? app.book[id]?.colour : nil }
    var hasBackground: Bool { host.hasNoteBackgrounds && (Look.isCards || tint != nil) }
    func restyle() { appearance = tint.flatMap { Look.appearance($0) } }

    /// True in the middle of typing an accent or a character that takes several keys.
    var isComposing: Bool { parts.contains { $0.text?.hasMarkedText() == true } }
    var isFocused: Bool { (window?.firstResponder as? NSView)?.isDescendant(of: self) ?? false }
    private var focusedPart: Int? { parts.firstIndex { $0.text != nil && window?.firstResponder === $0.text } }
    private var body: String { Markdown.join(parts.map(\.segment)) }

    // MARK: Content

    func load(_ body: String) {
        loading = true
        defer { loading = false }
        parts.forEach { $0.removeFromSuperview() }
        sourceBar.forEach { $0.removeFromSuperview() }; sourceBar = []
        if isSource {
            parts = [TextPart(body, source: true, owner: self)]
            sourceBar = [IconButton("Done", .done) { [weak self] in self?.toggleSource() },
                         IconButton("Copy as Markdown", .copy) { [weak self] in self.map { $0.app.copy($0.body, "Copied as Markdown") } }]
            sourceBar.forEach(clip.addSubview)
        } else {
            parts = Markdown.split(body).map { segment in
                switch segment {
                case .text(let text): return TextPart(text, source: false, owner: self)
                case .table(let source): return makeTable(source) ?? TextPart(source, source: false, owner: self)
                case .code(let language, let code): return CodePart(language: language, code, owner: self) { [weak self] in self?.app.copy($0, "Code copied") }
                case .image(let alt, let file): return ImagePart(alt: alt, file: file, folder: app.imageFolder) { [weak self] in self?.remove($0) }
                }
            }
        }
        for part in parts {
            clip.addSubview(part)
            (part as? TextPart)?.onHeight = { [weak self] in self.map { $0.host.noteChangedHeight($0) } }
        }
        refreshPlaceholder()
        refreshTerms()
        needsLayout = true
    }

    /// Reloads when the note changed somewhere else, for example through Undo.
    func refresh() {
        guard !editing else { return }
        if let note = app.book[id], note.body != body {
            // Another Mac may change the note you are in. The cursor stays about where it was, and Undo brings the old text back.
            let at = focusedPart.map { ($0, parts[$0].text?.selectedRange().location ?? 0, (parts[$0] as? TablePart)?.cell) }
            if at != nil { remember() }
            load(note.body)
            if let (part, location, cell) = at { focus(part: min(part, parts.count - 1), at: location, cell: cell) }
        }
        for case let image as ImagePart in parts { image.look() }
        refreshPlaceholder(); refreshTerms(); restyle(); needsDisplay = true
    }
    private func refreshPlaceholder() { if parts.count == 1 { (parts[0] as? TextPart)?.placeholder = isDraft ? "New note" : "Note" } }
    private func refreshTerms() { 
        for part in parts { (part as? TextPart)?.terms = host.searchTerms; (part as? TablePart)?.terms = host.searchTerms }
    }

    private func makeTable(_ source: String) -> TablePart? {
        guard let part = TablePart(source, owner: self) else { return nil }
        part.willChange = { [weak self] in self?.remember() }
        part.didChange = { [weak self] in self?.save() }
        part.onResize = { [weak self] in self.map { $0.host.noteChangedHeight($0) } }
        part.onCopy = { [weak self] in $0.copy(to: Clipboard.board); self?.app.say("Table copied") }
        part.onDelete = { [weak self, weak part] in if let part { self?.remove(part) } }
        return part
    }

    private func save() {
        app.book.edit(id, body: body)
        app.noteEdited(id)
        host.noteChangedHeight(self)
    }

    /// Swaps the parts for new ones, as one undo step, and puts the cursor somewhere useful.
    private func rebuild(_ segments: [Segment], focus part: Int, at location: Int) {
        load(Markdown.join(Markdown.spaced(segments)))
        save()
        focus(part: part, at: location)
    }
    private func remember(_ kind: String = "other") { app.history(id).record(step, kind: kind) }
    private var step: NoteHistory.Step {
        let i = focusedPart ?? parts.lastIndex { $0.text != nil } ?? 0
        return .init(body: body, part: i, range: parts.indices.contains(i) ? parts[i].text?.selectedRange() ?? NSRange() : NSRange(), cell: (parts.indices.contains(i) ? parts[i] as? TablePart : nil)?.cell)
    }

    // MARK: Focus

    func focus(atEnd: Bool = true) {
        guard let i = atEnd ? parts.lastIndex(where: { $0.text != nil }) : parts.firstIndex(where: { $0.text != nil }) else {
            return rebuild(parts.map(\.segment) + [.text("")], focus: parts.count, at: 0)
        }
        focus(part: i, at: atEnd ? .max : 0)
    }
    private func focus(part: Int, at location: Int, cell: TablePart.Cell? = nil) {
        guard parts.indices.contains(part), let text = parts[part].text else { return }
        if let table = parts[part] as? TablePart {
            return table.open(cell ?? .init(row: location == 0 ? 0 : table.table.rows.count - 1, column: 0))
        }
        window?.makeFirstResponder(text)
        text.setSelectedRange(NSRange(location: min(location, text.ns.length), length: 0))
        host.noteChangedHeight(self)
        text.scrollRangeToVisible(text.selectedRange())
    }
    /// Called whenever the keyboard focus moves anywhere in the window.
    func focusMoved() {
        for part in parts { (part as? TextPart)?.cursorMoved(); (part as? TablePart)?.focusChanged() }
        if isDraft { needsDisplay = true }
    }

    // MARK: Actions from the keyboard

    var focusedTable: TablePart? { parts.compactMap { $0 as? TablePart }.first { $0.cell != nil } }
    var images: [ImagePart] { parts.compactMap { $0 as? ImagePart } }
    /// Whether the box on the line with the cursor is ticked. Nil when there is none.
    var tickAtCursor: Bool? { focusedPart.flatMap { parts[$0] as? TextPart }?.tickAtCursor }
    func tick() {
        guard let i = focusedPart, let part = parts[i] as? TextPart, let done = part.tickAtCursor else { return }
        part.tick()
        Voice.say(done ? "Not ticked" : "Ticked")
    }

    // MARK: Actions from the icons

    func addChecklist() {
        remember()
        if let i = focusedPart, let part = parts[i] as? TextPart {
            let view = part.view, line = view.lineRange(at: view.caret), text = view.ns.substring(with: line)
            if let p = Markdown.prefix(of: text), case .check = p.kind {} else {
                // The line with the cursor becomes the first item.
                let p = Markdown.prefix(of: text), length = p?.length ?? 0
                view.replace(NSRange(location: line.location, length: length), "- [ ] ", select: NSRange(location: view.caret - min(length, view.caret - line.location) + 6, length: 0))
                window?.makeFirstResponder(view)
                return
            }
        }
        var list = parts.map(\.segment)
        if case .text(let text)? = list.last { list[list.count - 1] = .text(text.isEmpty ? "- [ ] " : text + "\n- [ ] ") } else { list.append(.text("- [ ] ")) }
        rebuild(list, focus: list.count - 1, at: .max)
    }

    func addTable() { insertBlock(.table(Table.empty().source)) }
    func addCode() { insertBlock(.code(language: "", "")) }
    private func insertBlock(_ block: Segment) {
        remember()
        var list = parts.map(\.segment), at = (focusedPart ?? list.count - 1) + 1
        if at > 0, list[at - 1] == .text("") { list.remove(at: at - 1); at -= 1 }
        list.insert(block, at: at)
        rebuild(list, focus: at, at: 0)
    }

    func toggleSource() {
        let text = body
        isSource.toggle()
        load(text)
        host.noteChangedHeight(self)
        focus()
    }

    private func remove(_ part: PartView) {
        guard let i = parts.firstIndex(where: { $0 === part }) else { return }
        remember()
        remove(at: i, cursorAbove: false)
    }
    private func remove(at i: Int, cursorAbove: Bool) {
        var list = parts.map(\.segment)
        list.remove(at: i)
        if list.isEmpty { list = [.text("")] }
        if i > 0, i < list.count, case .text(let above) = list[i - 1], case .text(let below) = list[i] {
            // The text above and below becomes one piece.
            list.replaceSubrange((i - 1)...i, with: [.text(above + "\n" + below)])
            return rebuild(list, focus: i - 1, at: above.utf16.count + (cursorAbove ? 0 : 1))
        }
        if cursorAbove, let before = list[..<i].lastIndex(where: { if case .image = $0 { return false } else { return true } }) { return rebuild(list, focus: before, at: .max) }
        rebuild(list, focus: min(i, list.count - 1), at: 0)
        if focusedPart == nil { focus() }
    }

    // MARK: Text events

    func textWillEdit(_ view: PadTextView, inserting text: String?, range: NSRange) {
        guard !loading else { return }
        editing = true
        let kind = (text ?? "").isEmpty ? (range.length == 1 ? "delete" : "other") : (text!.count == 1 && range.length == 0 && text != "\n" ? "type" : "other")
        lastTyped = text?.count == 1 && text != "\n"
        // Typing in the next cell is a new step.
        remember(parts.first { $0.text === view }.flatMap { ($0 as? TablePart)?.cell }.map { "\(kind) \($0)" } ?? kind)
    }

    func textDidEdit(_ view: PadTextView) {
        editing = false
        guard !loading, let i = parts.firstIndex(where: { $0.text === view }) else { return }
        if let part = parts[i] as? TextPart {
            part.restyle()
            if !isSource, !view.hasMarkedText() {
                let new = Markdown.split(view.string)
                if new.count != 1 || new[0] != .text(view.string), !isTypingDashes(view, new) {
                    app.book.edit(id, body: body)
                    // The view is still handling the key, so swap it out right after.
                    let caret = view.caret
                    return DispatchQueue.main.async { [weak self] in self?.resplit(i, new, caret) }
                }
            }
        } else if let table = parts[i] as? TablePart { table.edited() } else { (parts[i] as? CodePart)?.restyle() }
        save()
    }
    private var lastTyped = false
    /// While the dashes under a table's names are still being typed, the text stays text.
    private func isTypingDashes(_ view: PadTextView, _ new: [Segment]) -> Bool {
        guard lastTyped, view.caret == NSMaxRange(view.lineRange(at: view.caret)) else { return false }
        let last = view.ns.substring(with: view.lineRange(at: view.caret))
        return new.contains { if case .table(let source) = $0 { return source.components(separatedBy: "\n").count == 2 && source.hasSuffix("\n" + last) } else { return false } }
    }

    /// Text turned into several parts, for example after pasting code.
    private func resplit(_ i: Int, _ new: [Segment], _ caret: Int) {
        guard parts.indices.contains(i) else { return }
        var list = parts.map(\.segment), at = 0, focus = (i, Int.max)
        list.replaceSubrange(i...i, with: new)
        for (n, segment) in new.enumerated() {
            let length = (Markdown.source(segment) as NSString).length
            if caret <= at + length {
                if case .code(let language, _) = segment { focus = (i + n, max(0, caret - at - language.utf16.count - 4)) } else { focus = (i + n, caret - at) }
                break
            }
            at += length + 1
        }
        if list.indices.contains(focus.0), case .image = list[focus.0] {
            if focus.0 + 1 == list.count { list.append(.text("")) }
            focus = (focus.0 + 1, 0)
        }
        rebuild(list, focus: focus.0, at: focus.1)
    }

    func textDidSelect(_ view: PadTextView) {
        // During an edit the text is not saved yet; textDidEdit formats it a moment later.
        if !loading, !editing, let part = parts.first(where: { $0.text === view }) as? TextPart, !view.hasMarkedText() { part.cursorMoved() }
    }

    func textReturn(_ view: PadTextView) -> Bool {
        guard let i = parts.firstIndex(where: { $0.text === view }) else { return false }
        if view.mode == .code, NSApp.currentEvent?.modifierFlags.contains(.command) == true { textLeave(view, up: false); return true }
        guard view.mode == .note, view.selectedRange().length == 0 else { return false }
        let line = view.lineRange(at: view.caret)
        guard view.caret == NSMaxRange(line) else { return false }
        let typed = view.ns.substring(with: line), block: Segment
        if let fence = Markdown.fence(typed), fence.ticks == "```" { block = .code(language: fence.language, "") }
        else if typed.hasPrefix("|"), typed.count > 2, let names = Table.cells(typed), names.count > 1 || typed.hasSuffix("|"), !Table.isBlank(names) { block = .table(Table.empty(names: names, rows: 1).source) }
        else { return false }
        remember()
        var new: [Segment] = []
        if line.location > 0 { new.append(.text(view.ns.substring(to: line.location - 1))) }
        new.append(block)
        if NSMaxRange(line) < view.ns.length { new.append(.text(view.ns.substring(from: NSMaxRange(line) + 1))) }
        var list = parts.map(\.segment)
        list.replaceSubrange(i...i, with: new)
        DispatchQueue.main.async { [weak self] in self?.rebuild(list, focus: i + (line.location > 0 ? 1 : 0), at: { if case .table = block { return .max } else { return 0 } }()) }
        return true
    }

    func textLeave(_ view: PadTextView, up: Bool) {
        guard let i = parts.firstIndex(where: { $0.text === view }) else { return }
        let next = up ? parts[..<i].lastIndex { $0.text != nil } : parts[(i + 1)...].firstIndex { $0.text != nil }
        if let next { return focus(part: next, at: up ? .max : 0) }
        if !up, view.mode == .code || view.mode == .cell || i < parts.count - 1 { return addTextBelow() }
        host.noteLeave(self, up: up)
    }

    /// There is always a way to write below code, a table or an image.
    private func addTextBelow() {
        remember()
        rebuild(parts.map(\.segment) + [.text("")], focus: parts.count, at: 0)
    }

    func textEmptyBackspace(_ view: PadTextView) {
        guard let i = parts.firstIndex(where: { $0.text === view }) else { return }
        if parts.count == 1 {
            if view.mode == .code || view.mode == .cell { remember(); DispatchQueue.main.async { [weak self] in self?.rebuild([.text("")], focus: 0, at: 0) } }
            return
        }
        remember()
        DispatchQueue.main.async { [weak self] in self?.remove(at: i, cursorAbove: true) }
    }

    func textPaste(image file: ImageFile, _ view: PadTextView) {
        guard let i = parts.firstIndex(where: { $0.text === view }) else { return }
        guard let name = app.keep(file) else { return app.say("The image could not be saved") }
        insert([.image(alt: "", file: name)], at: i, view, focusBelow: true)
    }
    func textPaste(table: Table, _ view: PadTextView) {
        guard let i = parts.firstIndex(where: { $0.text === view }) else { return }
        insert([.table(table.source)], at: i, view, focusBelow: false)
    }
    /// Splits the text at the cursor and puts a block in between.
    private func insert(_ block: [Segment], at i: Int, _ view: PadTextView, focusBelow: Bool) {
        remember()
        let r = view.selectedRange()
        var before = view.ns.substring(to: r.location), after = view.ns.substring(from: NSMaxRange(r)), new: [Segment] = []
        if before.hasSuffix("\n") { before.removeLast() }
        if after.hasPrefix("\n") { after.removeFirst() }
        if !before.isEmpty { new.append(.text(before)) }
        new += block
        if focusBelow || !after.isEmpty { new.append(.text(after)) }
        var list = parts.map(\.segment)
        list.replaceSubrange(i...i, with: new)
        if focusBelow { rebuild(list, focus: i + new.count - 1, at: 0) } else { rebuild(list, focus: i + (before.isEmpty ? 0 : 1), at: .max) }
    }

    func textEscape() { host.escape() }
    func canUndo(redo: Bool) -> Bool { redo ? !app.history(id).future.isEmpty : !app.history(id).past.isEmpty || app.canUndoToast }
    func textTick() { tick() }
    func textUndo(redo: Bool) {
        // A note that was just deleted or archived comes back first, although the cursor is in this one now.
        if !redo, app.canUndoToast, app.toastIsLatest { return app.undoToast() }
        guard let back = app.history(id).step(redo: redo, current: step) else { if !redo { app.undoToast() }; return }
        load(back.body)
        save()
        focus(part: back.part, at: NSMaxRange(back.range), cell: back.cell)
        if parts.indices.contains(back.part), let text = parts[back.part].text, NSMaxRange(back.range) <= text.ns.length { text.setSelectedRange(back.range) }
    }

    // MARK: Layout

    private func toggleFold() {
        unfolded.toggle()
        if !unfolded, isFocused { window?.makeFirstResponder(nil) }
        host.noteChangedHeight(self)
    }

    func height(for width: CGFloat) -> CGFloat {
        let pinned = app.book[id]?.pinned == true, inner = width - 2 * Look.inner
        var y: CGFloat = 0
        for (i, part) in parts.enumerated() {
            if i > 0 { y += 6 }
            let w = inner - (i == 0 && pinned && (part is TextPart || part is TablePart) ? 18 : 0), h = part.height(for: part is TablePart ? w + 2 * TablePart.padding : w)
            // The words in a table line up with the text above, so its cells reach a little further out.
            let out = part is TablePart ? TablePart.padding : 0
            part.frame = NSRect(x: Self.room - out, y: y, width: w + 2 * out, height: h)
            y += h
        }
        if !sourceBar.isEmpty {
            for (i, b) in sourceBar.enumerated() { b.frame = NSRect(x: Self.room + CGFloat(i) * 32, y: y + 6, width: 28, height: 26) }
            y += 32
        }
        let tooLong = host.canFold && y > Self.foldedHeight + 60
        folded = tooLong && !unfolded && !isFocused
        let shown = folded ? Self.foldedHeight : y
        clip.frame = NSRect(x: Look.inner - Self.room, y: Look.gap, width: inner + 2 * Self.room, height: shown)
        foldButton.isHidden = !(folded || (tooLong && unfolded))
        foldButton.icon = folded ? .unfold : .fold; foldButton.rename(folded ? "Show all" : "Show less")
        let bar: CGFloat = foldButton.isHidden ? 0 : 22
        foldButton.frame = NSRect(x: (width - 40) / 2, y: Look.gap + shown + 1, width: 40, height: 22)
        let whole = shown + bar + 2 * Look.gap
        return isDraft ? max(Self.draftHeight, whole + 8) : whole
    }

    override func draw(_ dirtyRect: NSRect) {
        if showsRule { Look.faint.setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill() }
        if hasBackground {
            (tint?.rgb.colour ?? Look.box).setFill()
            NSBezierPath(roundedRect: isDraft ? NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - 8) : bounds, xRadius: 10, yRadius: 10).fill()
        }
        if isDraft, isFocused {
            // A fresh piece of paper, clearly apart from the notes below.
            let sheet = NSBezierPath(roundedRect: NSRect(x: 0.5, y: 0.5, width: bounds.width - 1, height: bounds.height - 9), xRadius: 9, yRadius: 9)
            Look.ink(0.035).setFill(); sheet.fill()
            Look.ink(0.2).setStroke(); sheet.stroke()
        }
        if app.book[id]?.pinned == true {
            let pin = Icon.pin.path
            var place = AffineTransform(translationByX: bounds.width - Look.inner - 13, byY: Look.gap + (Look.line - 12) / 2)
            place.scale(0.88)
            pin.transform(using: place)
            Look.ink(0.8).set()
            pin.fill(); pin.stroke()
        }
    }
    /// A click beside the text still starts writing in the note.
    override func mouseDown(with event: NSEvent) {
        let y = clip.convert(event.locationInWindow, from: nil).y
        if let table = parts.last as? TablePart, y > table.frame.maxY - TablePart.toolRoom { return addTextBelow() }
        if let i = parts.lastIndex(where: { $0.text != nil && $0.frame.minY <= y }) ?? parts.firstIndex(where: { $0.text != nil }) {
            focus(part: i, at: .max)
        } else { focus() }
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }
