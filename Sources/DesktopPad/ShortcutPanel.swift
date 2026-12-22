import AppKit

/// A small window that waits for a new shortcut. What you press is used at once.
final class ShortcutPanel: NSObject, NSWindowDelegate {
    private unowned let app: AppModel
    let panel: PadPanel
    private let sheet = PlainSheet(), field = KeyField(), message = NSTextField(wrappingLabelWithString: "")
    private var reset: PlainButton!, none: PlainButton!
    private static let size = NSSize(width: 320, height: 212)
    var isOpen: Bool { panel.isVisible }

    init(app: AppModel) {
        self.app = app
        panel = PadPanel(size: Self.size, title: "Shortcut")
        super.init()
        panel.contentView = sheet; panel.styleMask.remove(.resizable)
        panel.level = .floating; panel.allowsKey = true; panel.delegate = self
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        build()
        panel.autorecalculatesKeyViewLoop = true
        panel.onCancel = { [weak self] in self?.hide() }
        field.onKeys = { [weak self] in self?.pressed($0) }
        field.onCancel = { [weak self] in self?.hide() }
    }

    func show() {
        app.pad.hotKey.pause() // So that the current one can be pressed here too.
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let area = screen?.visibleFrame { panel.setFrame(NSRect(x: area.midX - Self.size.width / 2, y: area.midY - Self.size.height / 2 + area.height * 0.12, width: Self.size.width, height: Self.size.height), display: true) }
        refresh()
        panel.orderFrontRegardless(); panel.makeKey(); panel.makeFirstResponder(field)
    }
    func hide() {
        guard isOpen else { return }
        panel.releaseKeyboard(); panel.orderOut(nil)
        app.pad.hotKey.resume()
    }
    /// It may not stay open unnoticed, because the shortcut rests meanwhile.
    func windowDidResignKey(_ notification: Notification) { hide() }

    func pressed(_ new: Shortcut) {
        if let problem = new.problem { field.shown = new.text; return say("\(problem) \(app.pad.hotKey.shortcut.map { "\($0.text) stays." } ?? "")", isWarning: true) }
        use(new)
    }
    private func use(_ new: Shortcut?) {
        guard app.setShortcut(new) else { refresh(); return say("macOS does not allow \(new?.text ?? "this")." , isWarning: true) }
        app.pad.hotKey.pause()
        refresh()
        panel.makeFirstResponder(field) // The button that was pressed may be gone.
        say(new == nil ? "The pad opens from the menu bar only." : "Saved. If nothing happens when you press it, another app may be using it too.", isWarning: false)
    }
    private func refresh() {
        field.shown = app.pad.hotKey.shortcut?.text ?? "None"
        reset.isHidden = app.pad.hotKey.shortcut == .standard; none.isHidden = app.pad.hotKey.shortcut == nil
        say("Press the new keys now. Esc closes this window.", isWarning: false)
    }
    private func say(_ text: String, isWarning: Bool) {
        message.stringValue = text; message.font = .systemFont(ofSize: 13, weight: isWarning ? .semibold : .regular)
        if isOpen { Voice.say(text, from: panel) }
    }
    var text: [String] { [field.shown, message.stringValue] }

    private func build() {
        let w = Self.size.width, put = { [sheet] (v: NSView, _ r: NSRect) in v.frame = r; sheet.addSubview(v) }
        let title = NSTextField(labelWithString: "Shortcut for the pad")
        title.font = .systemFont(ofSize: 15, weight: .semibold); title.textColor = PlainSheet.ink(1)
        put(title, NSRect(x: 16, y: 17, width: 220, height: 19))
        let close = IconButton("Close", .close) { [weak self] in self?.hide() }
        close.isReachable = true
        put(close, NSRect(x: w - 38, y: 14, width: 26, height: 26))
        put(field, NSRect(x: 16, y: 52, width: w - 32, height: 56))
        message.textColor = PlainSheet.ink(0.8)
        put(message, NSRect(x: 16, y: 118, width: w - 32, height: 36))
        reset = PlainButton("Back to \(Shortcut.standard.text)") { [weak self] in self?.use(.standard) }
        none = PlainButton("No shortcut") { [weak self] in self?.use(nil) }
        put(none, NSRect(x: 2, y: 168, width: 104, height: 28)); put(reset, NSRect(x: w - 12 - 120, y: 168, width: 120, height: 28))
    }
}

/// Shows the shortcut in large letters and takes every key while it has the keyboard.
final class KeyField: NSView {
    var onKeys: ((Shortcut) -> Void)?, onCancel: (() -> Void)?
    var shown = "" { didSet { held = ""; needsDisplay = true; setAccessibilityValue(shown) } }
    private var held = "" { didSet { needsDisplay = true } }

    init() { super.init(frame: .zero); setAccessibilityElement(true); setAccessibilityRole(.textField); setAccessibilityLabel("Shortcut") }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self else { return false }
        take(event); return true
    }
    override func keyDown(with event: NSEvent) { take(event) }
    func take(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        if event.keyCode == 53, flags.isEmpty { onCancel?(); return }
        // Tab goes to the buttons.
        if event.keyCode == 48, flags.isEmpty { window?.selectNextKeyView(nil); return }
        if event.keyCode == 48, flags == .shift { window?.selectPreviousKeyView(nil); return }
        if !event.isARepeat { onKeys?(Shortcut(key: Int(event.keyCode), flags)) }
    }
    /// Shows the keys you hold before the last one is pressed.
    override func flagsChanged(with event: NSEvent) {
        let f = event.modifierFlags
        held = (f.contains(.control) ? "⌃" : "") + (f.contains(.option) ? "⌥" : "") + (f.contains(.shift) ? "⇧" : "") + (f.contains(.command) ? "⌘" : "")
    }
    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
        PlainSheet.ink(0.07).setFill(); box.fill()
        PlainSheet.ink(0.4).setStroke(); box.lineWidth = 2; box.stroke()
        let s = NSAttributedString(string: held.isEmpty ? shown : held + " …", attributes: [.font: NSFont.systemFont(ofSize: 24, weight: .medium), .foregroundColor: PlainSheet.ink(1), .kern: 2]), size = s.size()
        s.draw(at: NSPoint(x: (bounds.width - size.width + 2) / 2, y: (bounds.height - size.height) / 2))
    }
}
