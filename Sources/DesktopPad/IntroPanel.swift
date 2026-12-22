import AppKit
import ServiceManagement

/// Opens the app when you log in, which macOS also lists in System Settings.
enum Login {
    private static var pretend: Bool? = ProcessInfo.processInfo.environment["PAD_DIR"] == nil ? nil : false
    static var isOn: Bool {
        get { pretend ?? (SMAppService.mainApp.status == .enabled) }
        set {
            if pretend != nil { pretend = newValue; return } // Tests change nothing on this Mac.
            do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { NSLog("login item: %@", error.localizedDescription) }
            // macOS may want you to allow it first.
            if newValue, SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        }
    }
}

/// Three things to try, the first time the app opens. Each one is ticked when you have done it.
/// The window does not take the keyboard, so you can try them right away.
final class IntroPanel: NSObject {
    enum Step: Int, CaseIterable { case open, write, back }
    private unowned let app: AppModel
    let panel: PadPanel
    private let sheet = PlainSheet(), title = NSTextField(labelWithString: "")
    private var rows: [IntroRow] = [], login: IntroRow!, done: PlainButton!
    private(set) var finished = Set<Step>()
    private static let width: CGFloat = 320
    var isOpen: Bool { panel.isVisible }

    init(app: AppModel) {
        self.app = app
        panel = PadPanel(size: NSSize(width: Self.width, height: 380), title: "Welcome")
        super.init()
        panel.contentView = sheet; panel.styleMask.remove(.resizable); panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.onCancel = { [weak self] in self?.hide() }
        build()
    }

    func show() {
        finished = []; refresh()
        let pad = app.pad.panel.frame, size = panel.frame.size
        if let area = app.pad.panel.screen?.visibleFrame {
            let right = pad.maxX + 16, x = right + size.width <= area.maxX ? right : pad.minX - 16 - size.width
            panel.setFrame(Surface.fitted(NSRect(x: x, y: pad.maxY - size.height, width: size.width, height: size.height), to: app.pad.panel.screen), display: true)
        }
        panel.orderFrontRegardless()
        Voice.say("Welcome to your pad. " + rows.map { $0.name + ". " + $0.detail }.joined(separator: " "), from: panel)
    }
    func hide() {
        app.defaults.set(true, forKey: "introduced")
        if isOpen { panel.releaseKeyboard(); panel.orderOut(nil) }
    }

    /// Called by the pad when something happened.
    func did(_ step: Step) {
        guard isOpen, !finished.contains(step), step != .back || finished.contains(.open) else { return }
        finished.insert(step)
        if finished.count == Step.allCases.count { app.defaults.set(true, forKey: "introduced") }
        refresh()
        Voice.say(finished.count == Step.allCases.count ? "That is all. " + title.stringValue : rows[step.rawValue].name + ", done", from: panel)
    }

    func refresh() {
        let key = app.pad.hotKey.shortcut?.text
        rows[0].name = key.map { "Press \($0)" } ?? "Click the pad"
        rows[0].detail = "The pad comes to the front, from any app."
        rows[1].name = "Write something"; rows[1].detail = "Every letter is saved at once."
        rows[2].name = "Press Esc"; rows[2].detail = "The pad goes back to your desktop."
        for s in Step.allCases { rows[s.rawValue].isOn = finished.contains(s) }
        login.isOn = Login.isOn
        title.stringValue = finished.count == Step.allCases.count ? "You know the pad now" : "Three things to try"
        done.title = finished.count == Step.allCases.count ? "Done" : "Skip"; done.setAccessibilityLabel(done.title)
    }
    var text: [String] { [title.stringValue] + rows.map { ($0.isOn ? "✓ " : "") + $0.name } }

    private func build() {
        let w = Self.width, put = { [sheet] (v: NSView, _ r: NSRect) in v.frame = r; sheet.addSubview(v) }
        title.font = .systemFont(ofSize: 17, weight: .semibold); title.textColor = PlainSheet.ink(1)
        put(title, NSRect(x: 20, y: 20, width: w - 40, height: 22))
        var y: CGFloat = 58
        for _ in Step.allCases { let r = IntroRow(isBox: false); rows.append(r); put(r, NSRect(x: 12, y: y, width: w - 24, height: 50)); y += 54 }
        y += 8
        let more = NSTextField(wrappingLabelWithString: "Point at a note for its icons, or press ⌘K while writing to see everything it can do. The rest is in the menu bar icon.")
        more.font = .systemFont(ofSize: 13); more.textColor = PlainSheet.ink(0.78)
        put(more, NSRect(x: 20, y: y, width: w - 40, height: 52)); y += 62
        login = IntroRow(isBox: true) { [weak self] in Login.isOn.toggle(); self?.refresh() }
        login.name = "Open at login"
        put(login, NSRect(x: 12, y: y, width: 170, height: 30))
        done = PlainButton("Skip") { [weak self] in self?.hide() }
        done.isFilled = true
        put(done, NSRect(x: w - 20 - 76, y: y, width: 76, height: 30))
        panel.setContentSize(NSSize(width: w, height: y + 48))
    }
}

/// A line with a mark in front: a step that ticks itself, or a box you can click.
final class IntroRow: NSButton {
    var name = "" { didSet { refresh() } }
    var detail = "" { didSet { refresh() } }
    var isOn = false { didSet { refresh() } }
    private let isBox: Bool, run: () -> Void
    init(isBox: Bool, _ run: @escaping () -> Void = {}) {
        self.isBox = isBox; self.run = run
        super.init(frame: .zero)
        title = ""; isBordered = false; target = self; action = #selector(go)
        setAccessibilityRole(isBox ? .checkBox : .staticText)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func go() { run() }
    private func refresh() {
        needsDisplay = true
        setAccessibilityLabel(isBox ? name : "\(name). \(detail)\(isOn ? " Done." : "")")
        if isBox { setAccessibilityValue(isOn ? 1 : 0) }
    }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { isBox && super.acceptsFirstResponder }
    /// Clicks on a step do nothing.
    override func hitTest(_ point: NSPoint) -> NSView? { isBox ? super.hitTest(point) : nil }
    override func draw(_ dirtyRect: NSRect) {
        let mark = NSRect(x: 9, y: 6, width: 18, height: 18), shape = isBox ? NSBezierPath(roundedRect: mark, xRadius: 5, yRadius: 5) : NSBezierPath(ovalIn: mark)
        shape.lineWidth = 1.5
        if isOn { PlainSheet.ink(1).setFill(); PlainSheet.ink(1).setStroke(); shape.fill() } else { PlainSheet.ink(isHighlighted ? 0.8 : 0.5).setStroke() }
        shape.stroke()
        if isOn {
            let tick = NSBezierPath(); tick.move(to: NSPoint(x: 13.5, y: 15.4)); tick.line(to: NSPoint(x: 16.6, y: 18.4)); tick.line(to: NSPoint(x: 22.6, y: 11.8))
            tick.lineWidth = 2; tick.lineCapStyle = .round; tick.lineJoinStyle = .round
            (Look.isDark(effectiveAppearance) ? NSColor(white: 0.17, alpha: 1) : .white).setStroke(); tick.stroke()
        }
        let write = { (s: String, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat, y: CGFloat) in (s as NSString).draw(at: NSPoint(x: 38, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: PlainSheet.ink(alpha)]) }
        write(name, isBox ? 13 : 14, isBox ? .regular : .semibold, 1, isBox ? 7 : 6)
        if !detail.isEmpty { write(detail, 13, .regular, 0.78, 26) }
    }
}
