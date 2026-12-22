import AppKit

/// The small panel beside the pad with everything about its look. The keyboard stays in the pad,
/// unless you open this with ⌘, to use it without a mouse.
final class AppearancePanel: NSObject {
    private unowned let app: AppModel
    let panel: PadPanel
    private let sheet = PlainSheet()
    private var tiles: [ThemeTile] = [], choices: [ChoiceRow] = []
    private var swatch: ColourButton!, slider: NSSlider!, more: NSPopUpButton!, close: IconButton!
    private static let width: CGFloat = 300
    var isOpen: Bool { panel.isVisible }

    init(app: AppModel) {
        self.app = app
        panel = PadPanel(size: NSSize(width: Self.width, height: 400), title: "Appearance")
        super.init()
        panel.contentView = sheet
        panel.styleMask.remove(.resizable)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        build()
        panel.autorecalculatesKeyViewLoop = true
        panel.onCancel = { [weak self] in self?.hide() }
        panel.onCommand = { [weak self] in if $0.matches(Command(title: "", key: ",")) || $0.matches(Command(title: "", key: "w")) { self?.hide(); return true } else { return false } }
        NotificationCenter.default.addObserver(self, selector: #selector(pickerLeft), name: NSWindow.didResignKeyNotification, object: nil)
    }

    // MARK: Opening and closing

    func toggle() { if isOpen { hide() } else { show() } }
    func show() {
        refresh(); place()
        panel.orderFrontRegardless()
        app.pad.refreshAppearanceButton()
    }
    /// Tab and the arrow keys go through everything, Space chooses, Esc closes.
    func takeKeyboard() {
        panel.allowsKey = true
        panel.makeKey(); panel.makeFirstResponder(tiles.first { $0.isOn } ?? tiles.first)
    }
    func hide() {
        guard isOpen else { return }
        if panel.isKeyWindow, app.pad.place == .front { app.pad.panel.makeKey() }
        panel.allowsKey = false; panel.makeFirstResponder(nil)
        if picker?.isVisible == true { picker?.orderOut(nil) }
        panel.orderOut(nil)
        app.pad.refreshAppearanceButton()
    }
    /// Beside the pad, on the side with room.
    func place() {
        let pad = app.pad.panel.frame, size = panel.frame.size
        guard let area = app.pad.panel.screen?.visibleFrame else { return }
        let right = pad.maxX + 12, x = right + size.width <= area.maxX ? right : pad.minX - 12 - size.width
        panel.setFrame(Surface.fitted(NSRect(x: x, y: pad.maxY - size.height, width: size.width, height: size.height), to: app.pad.panel.screen), display: true)
    }

    // MARK: The macOS colour picker

    private var picker: NSColorPanel?
    /// The pad stays in front while a colour is being picked.
    var isPicking: Bool { picker?.isKeyWindow == true || panel.isKeyWindow }

    private func pickColour() {
        let p = NSColorPanel.shared
        picker = p
        p.showsAlpha = false; p.isContinuous = true; p.hidesOnDeactivate = false; p.level = .floating
        p.setTarget(nil); p.setAction(nil)
        p.color = swatch.colour
        p.setTarget(self); p.setAction(#selector(colourPicked(_:)))
        if PadPanel.isQuiet { return }
        p.setFrameTopLeftPoint(NSPoint(x: panel.frame.minX, y: panel.frame.minY - 8))
        p.setFrame(Surface.fitted(p.frame, to: panel.screen), display: true)
        p.orderFrontRegardless()
    }
    @objc private func colourPicked(_ sender: NSColorPanel) { if isOpen, let rgb = RGB(sender.color) { change { $0.paper = rgb.hex } } }
    @objc private func pickerLeft(_ note: Notification) {
        guard let left = note.object as? NSWindow, left === picker || left === panel else { return }
        if left === panel { panel.allowsKey = false }
        DispatchQueue.main.async { [weak self] in if let self, self.isOpen { self.app.pad.keyboardLeft() } }
    }

    // MARK: Changes

    private func change(_ edit: (inout Theme) -> Void) {
        var theme = Look.theme
        edit(&theme)
        app.setLook(theme, coloursNotes: Look.coloursNotes)
    }
    @objc private func slid() { change { $0.clear = slider.doubleValue } }
    @objc private func pickedFont() { if let name = more.selectedItem?.representedObject as? String { change { $0.font = name } } }

    // MARK: Layout

    private func build() {
        var y: CGFloat = 14
        let side: CGFloat = 16, inner = Self.width - 2 * side
        let put = { [sheet] (v: NSView, _ r: NSRect) in v.frame = r; sheet.addSubview(v) }
        let words = { (t: String, bold: Bool) -> NSTextField in
            let l = NSTextField(labelWithString: t)
            l.font = .systemFont(ofSize: bold ? 15 : 13, weight: bold ? .semibold : .regular); l.textColor = PlainSheet.ink(1)
            return l
        }
        put(words("Appearance", true), NSRect(x: side, y: y + 3, width: 110, height: 19))
        close = IconButton("Close", .close) { [weak self] in self?.hide() }
        close.isReachable = true
        put(close, NSRect(x: Self.width - 38, y: y, width: 26, height: 26))
        let reset = PlainButton("Back to default") { [weak self] in self?.app.setLook(.plain, coloursNotes: false) }
        put(reset, NSRect(x: Self.width - 38 - 112, y: y, width: 110, height: 26))
        y += 40
        let w = (inner - 20) / 3
        for (i, theme) in Theme.all.enumerated() {
            let tile = ThemeTile(theme) { [weak self] in self?.app.setLook(theme, coloursNotes: Look.coloursNotes) }
            tiles.append(tile)
            put(tile, NSRect(x: side + CGFloat(i % 3) * (w + 10), y: y + CGFloat(i / 3) * 82, width: w, height: 76))
        }
        y += 172
        put(words("Paper", false), NSRect(x: side, y: y + 5, width: 90, height: 17))
        swatch = ColourButton { [weak self] in self?.pickColour() }
        put(swatch, NSRect(x: side + 104, y: y, width: 46, height: 26))
        y += 36
        put(words("Transparency", false), NSRect(x: side, y: y + 2, width: 90, height: 17))
        slider = KeySlider(value: 0, minValue: 0, maxValue: 1, target: self, action: #selector(slid))
        slider.controlSize = .small; slider.setAccessibilityLabel("Transparency")
        put(slider, NSRect(x: side + 104, y: y, width: inner - 104, height: 20))
        y += 32
        let row = { [weak self] (title: String, options: [(String, String)], now: @escaping () -> String, pick: @escaping (String) -> Void) in
            guard let self else { return }
            put(words(title, false), NSRect(x: side, y: y, width: inner, height: 17))
            let r = ChoiceRow(title, options, now, pick)
            self.choices.append(r)
            put(r, NSRect(x: side, y: y + 21, width: inner, height: 30))
            y += 61
        }
        row("Font", Theme.fonts, { Look.theme.font }) { [weak self] v in self?.change { $0.font = v } }
        more = KeyPopUp(frame: .zero, pullsDown: false)
        more.controlSize = .small; more.font = .systemFont(ofSize: 12); more.target = self; more.action = #selector(pickedFont)
        more.setAccessibilityLabel("Other font"); more.toolTip = "Any font on this Mac"
        put(more, NSRect(x: side - 2, y: y - 6, width: inner + 4, height: 22))
        y += 28
        row("Text size and spacing", Theme.Spacing.allCases.map { ($0.rawValue.capitalized, $0.rawValue) }, { Look.theme.spacing.rawValue }) { [weak self] v in self?.change { $0.spacing = .init(rawValue: v)! } }
        row("Notes", Theme.Style.allCases.map { ($0.rawValue.capitalized, $0.rawValue) }, { Look.theme.style.rawValue }) { [weak self] v in self?.change { $0.style = .init(rawValue: v)! } }
        row("Colour for each note", [("Off", "off"), ("On", "on")], { Look.coloursNotes ? "on" : "off" }) { [weak self] v in self?.app.setLook(Look.theme, coloursNotes: v == "on") }
        panel.setContentSize(NSSize(width: Self.width, height: y + 4))
    }

    private func fillFonts() {
        let font = Look.theme.font, isOwn = !Theme.fonts.contains { $0.1 == font }
        if more.numberOfItems == 0 {
            more.addItem(withTitle: "Other font…")
            for name in NSFontManager.shared.availableFontFamilies.sorted() where !name.hasPrefix(".") {
                more.addItem(withTitle: name)
                more.lastItem?.representedObject = name
            }
        }
        if isOwn, let item = more.itemArray.first(where: { $0.representedObject as? String == font }) { more.select(item) } else { more.selectItem(at: 0) }
    }

    /// Shows the current settings.
    func refresh() {
        fillFonts()
        tiles.forEach { $0.isOn = $0.theme.name == Look.theme.name }
        swatch.colour = Look.theme.paper.flatMap { RGB($0) }?.colour ?? Look.paper
        slider.doubleValue = Look.theme.clear
        choices.forEach { $0.refresh() }
        Look.restyle(sheet)
    }
}

/// The panel has its own plain colours, so it stays readable whatever the pad looks like.
final class PlainSheet: NSView {
    static func ink(_ alpha: CGFloat) -> NSColor { NSColor(name: nil) { NSColor(white: Look.isDark($0) ? 0.96 : 0.1, alpha: alpha) } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 14; layer?.cornerCurve = .continuous; layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (Look.isDark(effectiveAppearance) ? NSColor(white: 0.17, alpha: 1) : .white).cgColor
            layer?.borderWidth = 0.5; layer?.borderColor = Self.ink(0.16).cgColor
        }
    }
}

/// A button that draws its title in the panel's own colours.
class PlainButton: DrawnButton {
    /// The main button of a window.
    var isFilled = false
    private let run: () -> Void
    var isOn = false { didSet { needsDisplay = true; setAccessibilityValue(isOn ? "on" : "off") } }
    var isHovering = false { didSet { needsDisplay = true } }
    init(_ name: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(frame: .zero)
        title = name; isBordered = false; target = self; action = #selector(go); isReachable = true
        setAccessibilityLabel(name)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func go() { run() }
    override var isFlipped: Bool { true }
    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }
    func write(_ text: String, _ font: NSFont, in r: NSRect, _ colour: NSColor = PlainSheet.ink(1)) {
        let s = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: colour]), size = s.size()
        s.draw(at: NSPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2))
    }
    override func draw(_ dirtyRect: NSRect) {
        if isHovering || isHighlighted { PlainSheet.ink(isHighlighted ? 0.16 : 0.08).setFill(); NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }
        if isFilled {
            PlainSheet.ink(isHighlighted ? 0.75 : isHovering ? 0.88 : 1).setFill(); NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
            return write(title, .systemFont(ofSize: 13, weight: .semibold), in: bounds, Look.isDark(effectiveAppearance) ? NSColor(white: 0.1, alpha: 1) : .white)
        }
        write(title, .systemFont(ofSize: 13), in: bounds)
    }
}

/// One theme: its paper, ink and font, with the name underneath.
final class ThemeTile: PlainButton {
    let theme: Theme
    init(_ theme: Theme, _ run: @escaping () -> Void) { self.theme = theme; super.init(theme.name, run) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let box = NSRect(x: 3, y: 3, width: bounds.width - 6, height: 48), paper = Look.paperRGB(theme, dark: Look.isDark(effectiveAppearance))
        let shape = NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8)
        paper.colour.setFill(); shape.fill()
        PlainSheet.ink(isHovering ? 0.5 : 0.22).setStroke(); shape.stroke()
        if isOn { let ring = NSBezierPath(roundedRect: box.insetBy(dx: -2, dy: -2), xRadius: 10, yRadius: 10); ring.lineWidth = 2; PlainSheet.ink(1).setStroke(); ring.stroke() }
        write("Aa", Look.make(theme.font, 19), in: box, (paper.isDark ? Look.lightInk : Look.darkInk).colour)
        write(title, .systemFont(ofSize: 13, weight: isOn ? .semibold : .regular), in: NSRect(x: 0, y: 55, width: bounds.width, height: 18))
    }
}

/// Shows the paper colour and opens the colour picker.
final class ColourButton: PlainButton {
    var colour = NSColor.white { didSet { needsDisplay = true } }
    init(_ run: @escaping () -> Void) { super.init("Paper colour", run); toolTip = "Choose any colour" }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
        colour.setFill(); p.fill()
        PlainSheet.ink(isHovering ? 0.7 : 0.35).setStroke(); p.stroke()
    }
}

/// A row of choices where one is selected.
final class ChoiceRow: NSView {
    private var buttons: [Choice] = []
    private let now: () -> String
    final class Choice: PlainButton {
        let value: String
        init(_ name: String, _ value: String, _ run: @escaping () -> Void) { self.value = value; super.init(name, run) }
        required init?(coder: NSCoder) { fatalError() }
        override func draw(_ dirtyRect: NSRect) {
            if isOn {
                (Look.isDark(effectiveAppearance) ? NSColor(white: 0.36, alpha: 1) : .white).setFill()
                let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
                p.fill(); PlainSheet.ink(0.16).setStroke(); p.stroke()
            } else if isHovering { PlainSheet.ink(0.06).setFill(); NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }
            write(title, .systemFont(ofSize: 13, weight: isOn ? .semibold : .regular), in: bounds)
        }
    }
    init(_ title: String, _ options: [(String, String)], _ now: @escaping () -> String, _ pick: @escaping (String) -> Void) {
        self.now = now
        super.init(frame: .zero)
        buttons = options.map { name, value in let b = Choice(name, value) { pick(value) }; b.setAccessibilityLabel("\(title): \(name)"); return b }
        buttons.forEach(addSubview)
        setAccessibilityElement(true); setAccessibilityRole(.radioGroup); setAccessibilityLabel(title)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    func refresh() { buttons.forEach { $0.isOn = $0.value == now() } }
    override func layout() {
        super.layout()
        let w = (bounds.width - 4) / CGFloat(buttons.count)
        for (i, b) in buttons.enumerated() { b.frame = NSRect(x: 2 + CGFloat(i) * w, y: 2, width: w, height: bounds.height - 4) }
    }
    override func draw(_ dirtyRect: NSRect) { PlainSheet.ink(0.08).setFill(); NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill() }
}

private extension NSView {
    func moveOn(_ event: NSEvent) -> Bool {
        guard event.keyCode == 48 else { return false }
        if event.modifierFlags.contains(.shift) { window?.selectPreviousKeyView(nil) } else { window?.selectNextKeyView(nil) }
        return true
    }
}
/// Reachable with Tab, whatever is set in System Settings.
final class KeySlider: NSSlider {
    override var acceptsFirstResponder: Bool { NSApp.currentEvent?.type != .leftMouseDown }
    override func keyDown(with event: NSEvent) {
        let step = [123: -0.1, 125: -0.1, 124: 0.1, 126: 0.1][Int(event.keyCode)]
        if let step { doubleValue += step; sendAction(action, to: target) } else if !moveOn(event) { super.keyDown(with: event) }
    }
    override var canBecomeKeyView: Bool { true }
}
final class KeyPopUp: NSPopUpButton {
    override var acceptsFirstResponder: Bool { NSApp.currentEvent?.type != .leftMouseDown }
    override func keyDown(with event: NSEvent) { if !moveOn(event) { super.keyDown(with: event) } }
    override var canBecomeKeyView: Bool { true }
}
