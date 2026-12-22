import AppKit
import Carbon.HIToolbox

/// A key with ⌃, ⌥, ⇧ or ⌘. It is kept by its place on the keyboard, and shown with the letter it has there now.
struct Shortcut: Codable, Equatable {
    var key: Int, control = false, option = false, shift = false, command = false
    static let standard = Shortcut(key: kVK_ANSI_N, control: true, option: true)

    init(key: Int, control: Bool = false, option: Bool = false, shift: Bool = false, command: Bool = false) {
        self.key = key; self.control = control; self.option = option; self.shift = shift; self.command = command
    }
    init(key: Int, _ flags: NSEvent.ModifierFlags) {
        self.init(key: key, control: flags.contains(.control), option: flags.contains(.option), shift: flags.contains(.shift), command: flags.contains(.command))
    }

    var flags: NSEvent.ModifierFlags {
        var f = NSEvent.ModifierFlags()
        if control { f.insert(.control) }; if option { f.insert(.option) }; if shift { f.insert(.shift) }; if command { f.insert(.command) }
        return f
    }
    var carbon: Int { (control ? controlKey : 0) | (option ? optionKey : 0) | (shift ? shiftKey : 0) | (command ? cmdKey : 0) }

    // MARK: Which ones are allowed

    /// Why this one would get in the way, or nil when it is fine.
    var problem: String? {
        let isF = Self.functionKeys[key] != nil
        if keyName.isEmpty { return "This key cannot be used." }
        if isTakenByMac { return "macOS already uses \(text)." }
        if !isF, !control, !command { return option ? "\(text) types a character. Add ⌃ or ⌘." : "Hold ⌃, ⌥ or ⌘ as well." }
        if command, !control, !option { return "Other apps need \(text). Add ⌃ or ⌥." }
        return nil
    }
    /// Shortcuts that are switched on in System Settings, such as taking a screenshot.
    private var isTakenByMac: Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let keys = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        return keys.contains {
            guard ($0[kHISymbolicHotKeyEnabled as String] as? NSNumber)?.boolValue == true, let mods = ($0[kHISymbolicHotKeyModifiers as String] as? NSNumber)?.intValue else { return false }
            // fn+N is not N. Arrows and F keys always count as pressed with fn.
            if mods & Int(kEventKeyModifierFnMask) != 0, Self.functionKeys[key] == nil, Self.names[key] == nil { return false }
            return ($0[kHISymbolicHotKeyCode as String] as? NSNumber)?.intValue == key && mods & (controlKey | optionKey | shiftKey | cmdKey) == carbon
        }
    }

    // MARK: How it looks

    var text: String { (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + keyName }
    /// For the menu, which draws the modifier keys itself.
    var menuKey: String {
        if let n = Self.functionKeys[key] { return String(UnicodeScalar(UInt32(NSF1FunctionKey + n - 1))!) }
        return Self.menuKeys[key] ?? letter.lowercased()
    }
    var keyName: String { Self.functionKeys[key].map { "F\($0)" } ?? Self.names[key] ?? letter }

    private static let functionKeys = Dictionary(uniqueKeysWithValues: zip([kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20], 1...))
    private static let names = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
                                kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟"]
    private static let menuKeys = [kVK_Space: " ", kVK_Return: "\r", kVK_Tab: "\t", kVK_Delete: "\u{8}", kVK_ForwardDelete: "\u{7f}", kVK_LeftArrow: "\u{f702}", kVK_RightArrow: "\u{f703}", kVK_UpArrow: "\u{f700}", kVK_DownArrow: "\u{f701}",
                                   kVK_Home: "\u{f729}", kVK_End: "\u{f72b}", kVK_PageUp: "\u{f72c}", kVK_PageDown: "\u{f72d}"]
    /// What the key types on the current keyboard, for example Ş.
    private var letter: String {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(), let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "" }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var dead: UInt32 = 0, count = 0, chars = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { UCKeyTranslate($0.bindMemory(to: UCKeyboardLayout.self).baseAddress, UInt16(key), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &count, &chars) }
        guard status == noErr, count > 0 else { return "" }
        let s = String(utf16CodeUnits: chars, count: count)
        return s.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespaces.contains($0) } ? "" : s.uppercased()
    }
}

/// Listens for the shortcut in every app. Uses the Carbon call because it needs no Accessibility permission.
final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void
    private(set) var shortcut: Shortcut?
    var isRegistered: Bool { ref != nil }

    init(_ shortcut: Shortcut?, action: @escaping () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            Unmanaged<HotKey>.fromOpaque(context!).takeUnretainedValue().action()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        self.shortcut = shortcut
        resume()
    }

    /// Returns false, and keeps the old one, when macOS refuses the new one.
    @discardableResult func use(_ new: Shortcut?) -> Bool {
        let old = shortcut
        pause(); shortcut = new; resume()
        if new == nil || isRegistered { return true }
        shortcut = old; resume()
        return false
    }
    func pause() { if let ref { UnregisterEventHotKey(ref) }; ref = nil }
    func resume() {
        guard ref == nil, let s = shortcut else { return }
        var new: EventHotKeyRef?
        if RegisterEventHotKey(UInt32(s.key), UInt32(s.carbon), EventHotKeyID(signature: OSType(0x50414431), id: 1), GetApplicationEventTarget(), 0, &new) == noErr { ref = new }
    }

    deinit {
        pause()
        if let handler { RemoveEventHandler(handler) }
    }
}
