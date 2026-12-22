import AppKit

/// The window of the pad and of pulled-out notes. It takes the keyboard without activating the app,
/// so the app you were working in stays active and gets the keyboard back afterwards.
final class PadPanel: NSPanel {
    var onMouseDown: (() -> Void)?
    var onFocus: (() -> Void)?
    var onUndo: (() -> Void)?
    /// A shortcut that nothing else used, and Esc when nothing has the cursor.
    var onCommand: ((NSEvent) -> Bool)?, onCancel: (() -> Void)?
    /// On the desktop the pad must never take the keyboard, not even when the app starts.
    var allowsKey = false
    /// Self-test only: windows stay invisible and never take the keyboard.
    static var isQuiet = false
    private lazy var searchEditor = SearchEditor(frame: .zero)

    init(size: NSSize, title: String) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel, .resizable],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        allowsToolTipsWhenApplicationIsInactive = true
        self.title = title
        if Self.isQuiet { alphaValue = 0; ignoresMouseEvents = true }
    }

    private(set) static var ignored = 0
    /// While tests run invisibly, the real mouse must not count.
    static func ignoresMouse() -> Bool { if isQuiet { ignored += 1 }; return isQuiet }
    override var canBecomeKey: Bool { allowsKey && !Self.isQuiet }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { onMouseDown?() }
        super.sendEvent(event)
    }
    @discardableResult override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let done = super.makeFirstResponder(responder)
        onFocus?()
        return done
    }
    override func fieldEditor(_ create: Bool, for object: Any?) -> NSText? {
        guard object is SearchField else { return super.fieldEditor(create, for: object) }
        searchEditor.isFieldEditor = true
        return searchEditor
    }
    @objc func undo(_ sender: Any?) { onUndo?() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        return event.type == .keyDown && !event.modifierFlags.isDisjoint(with: [.command, .control]) && onCommand?(event) == true
    }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53, let onCancel { onCancel() } else { super.keyDown(with: event) } }

    /// Hands the keyboard back to the app you came from, while the window stays visible.
    func releaseKeyboard() {
        guard isKeyWindow else { return }
        let was = allowsKey
        allowsKey = false
        orderOut(nil)
        orderFrontRegardless()
        allowsKey = was
        if NSApp.isActive { NSApp.deactivate() }
    }
}

final class SearchField: NSTextField {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
final class SearchEditor: NSTextView {}

/// The strip along the top: click to collapse or open, drag to move.
final class StripView: NSView {
    static let openHeight: CGFloat = 22, pillHeight: CGFloat = 38
    var onClick: (() -> Void)?
    let name: String
    private let title = label(size: 14, weight: .semibold, color: Look.text), meta = label()
    private var start: NSPoint?
    private var hovering = false { didSet { needsDisplay = true } }
    var isCollapsed = false {
        didSet {
            title.isHidden = !isCollapsed; meta.isHidden = !isCollapsed
            toolTip = isCollapsed ? "Click to open, drag to move" : "Click to collapse, drag to move"
            needsDisplay = true
        }
    }

    init(name: String) {
        self.name = name
        super.init(frame: .zero)
        addSubview(title); addSubview(meta)
        setAccessibilityElement(true); setAccessibilityRole(.button)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        ({ isCollapsed = false })()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Sets the pill's text and returns the width it needs.
    func setPill(_ text: String, _ detail: String) -> CGFloat {
        title.stringValue = text; meta.stringValue = detail
        needsLayout = true
        let t = min(200, title.roomyWidth), m = detail.isEmpty ? 0 : meta.roomyWidth + 12
        return max(120, t + m + 28)
    }
    var pillText: String { title.stringValue + (meta.stringValue.isEmpty ? "" : " | " + meta.stringValue) }

    override func accessibilityLabel() -> String? { isCollapsed ? "Open \(name): \(pillText.replacingOccurrences(of: " | ", with: ", "))" : "Collapse \(name)" }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func layout() {
        super.layout()
        let m = NSSize(width: meta.roomyWidth, height: meta.intrinsicContentSize.height), t = title.intrinsicContentSize
        meta.frame = NSRect(x: bounds.width - 14 - m.width, y: (bounds.height - m.height) / 2, width: m.width, height: m.height)
        title.frame = NSRect(x: 14, y: (bounds.height - t.height) / 2, width: bounds.width - 28 - (meta.stringValue.isEmpty ? 0 : m.width + 12), height: t.height)
    }
    override func draw(_ dirtyRect: NSRect) {
        guard !isCollapsed else { return }
        Look.ink(hovering ? 0.6 : 0.22).setFill()
        NSBezierPath(roundedRect: NSRect(x: bounds.midX - 16, y: bounds.midY - 2, width: 32, height: 4), xRadius: 2, yRadius: 2).fill()
    }

    override func mouseDown(with event: NSEvent) { start = event.locationInWindow }
    override func mouseDragged(with event: NSEvent) {
        guard let from = start else { return }
        if hypot(event.locationInWindow.x - from.x, event.locationInWindow.y - from.y) > 3 {
            start = nil
            window?.performDrag(with: event)
        }
    }
    override func mouseUp(with event: NSEvent) {
        if start != nil { start = nil; onClick?() }
    }
}

/// The rounded sheet behind everything.
final class SheetView: NSView {
    /// Set when the whole window has the colour of its note.
    var tint: NoteColour? { didSet { needsDisplay = true } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (tint?.rgb.colour ?? Look.paper.withAlphaComponent(1 - Look.transparency)).cgColor
            layer?.borderWidth = 0.5
            layer?.borderColor = Look.faint.cgColor
        }
    }
}

/// Keeps the thin, self-hiding scroll bar even when a mouse is connected, so no grey gutter appears.
final class PadScrollView: NSScrollView {
    init() {
        super.init(frame: .zero)
        drawsBackground = false; hasVerticalScroller = true; autohidesScrollers = true; super.scrollerStyle = .overlay
    }
    required init?(coder: NSCoder) { fatalError() }
    override var scrollerStyle: NSScroller.Style { get { .overlay } set { super.scrollerStyle = .overlay } }
}

/// What the pad and pulled-out notes share: a sheet with a strip that collapses to a pill,
/// and a remembered place on each display.
class Surface: NSObject, NSWindowDelegate {
    let panel: PadPanel, sheet = SheetView(), strip: StripView, content = FlippedView()
    var openSize: NSSize
    let minSize: NSSize
    private(set) var isPlacing = false
    private var isRestoring = false
    var isCollapsed: Bool { strip.isCollapsed }

    init(title: String, stripName: String, size: NSSize, minSize: NSSize) {
        panel = PadPanel(size: size, title: title)
        strip = StripView(name: stripName)
        openSize = size; self.minSize = minSize
        super.init()
        panel.contentView = sheet
        sheet.addSubview(content); sheet.addSubview(strip)
        panel.minSize = minSize
        panel.delegate = self
        strip.onClick = { [weak self] in self?.setCollapsed(!(self?.isCollapsed ?? false)) }
        arrange()
    }

    var tint: NoteColour? { nil }
    var notes: PadList? { nil }
    /// Applies the current theme.
    func restyle() {
        sheet.tint = tint
        panel.appearance = Look.appearance(tint)
        Look.restyle(sheet)
        arrange(); placeNotes(); refreshPill()
        panel.invalidateShadow()
    }

    /// For subclasses: text of the pill, saving, and laying out `content`.
    var pill: (title: String, detail: String) { ("", "") }
    func placeChanged(_ place: Placement) {}
    func layoutContent() {}
    func placeNotes() {}

    func arrange() {
        let size = panel.frame.size, h = isCollapsed ? size.height : StripView.openHeight
        strip.frame = NSRect(x: 0, y: 0, width: size.width, height: h)
        content.isHidden = isCollapsed
        guard !isCollapsed else { return }
        content.frame = NSRect(x: 0, y: h, width: size.width, height: max(0, size.height - h))
        layoutContent()
    }

    func setCollapsed(_ collapse: Bool) {
        guard collapse != isCollapsed else { return }
        let old = panel.frame
        if collapse {
            openSize = old.size
            panel.makeFirstResponder(nil)
        }
        isPlacing = true
        strip.isCollapsed = collapse
        if collapse {
            panel.styleMask.remove(.resizable)
            panel.minSize = NSSize(width: 80, height: StripView.pillHeight)
        } else {
            panel.minSize = minSize
            panel.styleMask.insert(.resizable)
        }
        let size = collapse ? NSSize(width: strip.setPill(pill.title, pill.detail), height: StripView.pillHeight) : openSize
        let frame = NSRect(x: old.minX, y: old.maxY - size.height, width: size.width, height: size.height)
        panel.setFrame(collapse ? frame : Self.fitted(frame, to: panel.screen), display: true)
        arrange()
        panel.invalidateShadow()
        isPlacing = false
        placeMoved()
    }

    /// Keeps the pill's text current, for example when a box is ticked elsewhere.
    func refreshPill() {
        guard isCollapsed else { return }
        let width = strip.setPill(pill.title, pill.detail)
        if width != panel.frame.width { panel.setFrame(NSRect(x: panel.frame.minX, y: panel.frame.minY, width: width, height: panel.frame.height), display: true); arrange() }
    }

    // MARK: Place on the display

    static func displayID(_ screen: NSScreen) -> String {
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() else { return "\(number)" }
        return CFUUIDCreateString(nil, uuid) as String
    }

    static func fitted(_ frame: NSRect, to screen: NSScreen?) -> NSRect {
        guard let area = screen?.visibleFrame else { return frame }
        var f = frame
        f.size.width = min(f.width, area.width)
        f.size.height = min(f.height, area.height)
        f.origin.x = min(max(f.minX, area.minX), area.maxX - f.width)
        f.origin.y = min(max(f.minY, area.minY), area.maxY - f.height)
        return f
    }

    var placement: Placement? {
        guard let screen = panel.screen else { return nil }
        let f = panel.frame, s = screen.frame
        return Placement(display: Self.displayID(screen), x: f.minX - s.minX, top: s.maxY - f.maxY, w: openSize.width, h: openSize.height, collapsed: isCollapsed)
    }

    func moveTo(_ place: Placement) {
        guard let screen = NSScreen.screens.first(where: { Self.displayID($0) == place.display }) ?? NSScreen.screens.first else { return }
        isPlacing = true
        openSize = NSSize(width: max(minSize.width, place.w), height: max(minSize.height, place.h))
        let size = isCollapsed ? panel.frame.size : openSize
        let frame = NSRect(x: screen.frame.minX + place.x, y: screen.frame.maxY - place.top - size.height, width: size.width, height: size.height)
        panel.setFrame(Self.fitted(frame, to: screen), display: true)
        arrange()
        isPlacing = false
    }

    /// Goes back to a saved place without saving it again.
    func restore(_ place: Placement) {
        isRestoring = true
        setCollapsed(place.collapsed)
        moveTo(place)
        isRestoring = false
    }

    private func placeMoved() {
        guard !isPlacing, !isRestoring else { return }
        if !isCollapsed { openSize = panel.frame.size }
        if let place = placement { placeChanged(place) }
    }
    func windowDidMove(_ notification: Notification) { placeMoved() }
    func windowDidResize(_ notification: Notification) { arrange() }
    func windowDidEndLiveResize(_ notification: Notification) { placeMoved() }
}
