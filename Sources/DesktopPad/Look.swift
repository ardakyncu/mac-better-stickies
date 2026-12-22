import AppKit

/// Colours, sizes and icons. Themes will replace these values later.
enum Look {
    static let size: CGFloat = 15, line: CGFloat = 22, row: CGFloat = 28
    static let outer: CGFloat = 8, inner: CGFloat = 12
    static let font = NSFont.systemFont(ofSize: size)
    static let mono = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    static func isDark(_ appearance: NSAppearance) -> Bool { appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    static func ink(_ alpha: CGFloat) -> NSColor {
        NSColor(name: nil) { isDark($0) ? NSColor(white: 0.95, alpha: alpha) : NSColor(white: 0.1, alpha: alpha) }
    }
    static let text = ink(1), quiet = ink(0.74), faint = ink(0.14), wash = ink(0.07)
    static let paper = NSColor(name: nil) { isDark($0) ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.992, alpha: 1) }
    static let match = NSColor(name: nil) { isDark($0) ? NSColor(red: 0.62, green: 0.47, blue: 0, alpha: 0.65) : NSColor(red: 1, green: 0.84, blue: 0.2, alpha: 0.6) }
}

/// The clipboard. The self-test swaps in its own, so it never touches yours.
enum Clipboard { static var board = NSPasteboard.general }

enum Icon: String {
    case checklist = "M2 4.2l1.3 1.3L5.8 3M8.5 4.2H14M2 11.2l1.3 1.3 2.5-2.5M8.5 11.2H14"
    case code = "M5.5 4.5L2 8l3.5 3.5M10.5 4.5L14 8l-3.5 3.5"
    case markdown = "M1.5 3.5h13v9h-13zM4 10V6l2 2.3L8 6v4M11.3 6v4M9.8 8.6l1.5 1.5 1.5-1.5"
    case archive = "M2 3h12v3H2zM3 6v7h10V6M6.5 8.7h3"
    case delete = "M2.5 4.5h11M6 4.5V2.8h4v1.7M4 4.5l.6 8.7h6.8l.6-8.7M6.8 7.2v3.4M9.2 7.2v3.4"
    case pin = "M5.5 2.5h5M6.2 2.5v4L4.2 9h7.6l-2-2.5v-4M8 9v4.5"
    case pullOut = "M9 3h4v4M13 3L8 8M6.5 4H3.500v8.500H12V9.500"
    case more = "M3.5 8h0M8 8h0M12.5 8h0"
    case table = "M2 3h12v10H2zM2 6.3h12M7 6.3V13"
    case addRow = "M2 2.5h12v5H2zM8 9.8v4.4M5.8 12h4.4"
    case addColumn = "M2.5 2h5v12h-5zM9.8 8h4.4M12 5.8v4.4"
    case deleteRow = "M2 2.5h12v5H2zM5.8 12h4.4"
    case deleteColumn = "M2.5 2h5v12h-5zM9.8 8h4.4"
    case sort = "M4.8 3v10M2.3 10.5L4.8 13l2.5-2.5M9.5 4H14M9.5 8h3.2M9.5 12h1.8"
    case sum = "M12 5V3H4l4.5 5L4 13h8v-2"
    case copy = "M5.5 5.5h8v8h-8zM3.2 10.5h-.7v-8h8v.7"
    case done = "M3 8.5l3.2 3.2L13 4.5"
    case back = "M9.5 3.5L5 8l4.5 4.5"
    case close = "M4 4l8 8M12 4l-8 8"
    case unfold = "M4 6.2l4 4 4-4"
    case fold = "M4 9.8l4-4 4 4"
    case search = "M10.2 10.2L13.5 13.5"

    /// Reads the small set of SVG path commands the icons use, on a 16-point grid with y pointing down.
    var path: NSBezierPath {
        let p = NSBezierPath()
        var numbers: [CGFloat] = [], command: Character = "M", token = ""
        var at = NSPoint.zero, start = NSPoint.zero
        func endToken() { if let n = Double(token) { numbers.append(n) }; token = "" }
        func apply() {
            endToken()
            var n = numbers[...]
            repeat {
                switch command {
                case "M": at = NSPoint(x: n.removeFirst(), y: n.removeFirst()); start = at; p.move(to: at); command = "L"
                case "L": at = NSPoint(x: n.removeFirst(), y: n.removeFirst()); p.line(to: at)
                case "l": at.x += n.removeFirst(); at.y += n.removeFirst(); p.line(to: at)
                case "H": at.x = n.removeFirst(); p.line(to: at)
                case "h": at.x += n.removeFirst(); p.line(to: at)
                case "V": at.y = n.removeFirst(); p.line(to: at)
                case "v": at.y += n.removeFirst(); p.line(to: at)
                default: p.close(); at = start
                }
            } while !n.isEmpty
            numbers = []
        }
        var first = true
        for c in rawValue {
            if c.isLetter { if !first { apply() }; first = false; command = c }
            else if c == " " { endToken() }
            else if c == "-" || (c == "." && token.contains(".")) { endToken(); token = String(c) }
            else { token.append(c) }
        }
        apply()
        if self == .search { p.appendOval(in: NSRect(x: 2.7, y: 2.7, width: 8.6, height: 8.6)) }
        p.lineWidth = self == .more ? 2.6 : self == .search ? 1.6 : 1.4
        p.lineCapStyle = .round; p.lineJoinStyle = .round
        return p
    }
}

/// A button that also works with the first click, while another app is in front.
class DrawnButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A small icon button. The name is both its tooltip and what VoiceOver reads.
final class IconButton: DrawnButton {
    var icon: Icon { didSet { needsDisplay = true } }
    var isOn = false { didSet { needsDisplay = true; setAccessibilityValue(isOn ? "on" : nil) } }
    private let run: () -> Void
    private var hovering = false { didSet { needsDisplay = true } }

    init(_ name: String, _ icon: Icon, _ run: @escaping () -> Void) {
        self.icon = icon; self.run = run
        super.init(frame: NSRect(x: 0, y: 0, width: 28, height: 26))
        title = ""; isBordered = false; target = self; action = #selector(go)
        rename(name)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    func rename(_ name: String) { toolTip = name; setAccessibilityLabel(name) }
    @objc private func go() { run() }
    override var isFlipped: Bool { true }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func viewDidHide() { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        if hovering || isOn || isHighlighted {
            Look.ink(isHighlighted ? 0.2 : 0.11).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        Look.ink(0.88).setStroke()
        let path = icon.path, shift = AffineTransform(translationByX: (bounds.width - 16) / 2, byY: (bounds.height - 16) / 2)
        path.transform(using: shift)
        path.stroke()
    }
}

/// A text button such as Undo or Restore.
final class WordButton: DrawnButton {
    private let run: () -> Void
    init(_ name: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(frame: .zero)
        title = name; isBordered = false; target = self; action = #selector(go)
        attributedTitle = NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: Look.text])
        sizeToFit()
        setFrameSize(NSSize(width: frame.width + 16, height: 26))
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func go() { run() }
}

extension NSTextField {
    /// The size a one-line label needs. AppKit's own answer is a hair too small and cuts off the end.
    var roomyWidth: CGFloat { (attributedStringValue.size().width + 6).rounded(.up) }
}

func label(_ text: String = "", size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = Look.quiet) -> NSTextField {
    let l = NSTextField(labelWithString: text)
    l.font = .systemFont(ofSize: size, weight: weight); l.textColor = color; l.lineBreakMode = .byTruncatingTail
    return l
}
