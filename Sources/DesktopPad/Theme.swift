import AppKit

/// Everything that can be changed about how the pad looks.
struct Theme: Codable, Equatable {
    enum Spacing: String, Codable, CaseIterable { case compact, normal, roomy }
    enum Style: String, Codable, CaseIterable { case plain, lined, cards }

    var name: String
    /// "#rrggbb", or nil for the paper that follows light and dark mode.
    var paper: String?
    /// "system", "serif", "rounded", "mono", or the name of an installed font.
    var font = "system"
    var spacing = Spacing.normal
    var style = Style.plain
    /// From 0 to 1, where 1 is as clear as the paper can be with readable text.
    var clear = 0.0

    static let plain = Theme(name: "Plain")
    static let all = [plain,
                      Theme(name: "Sticky", paper: "#ffe45c", font: "rounded"),
                      Theme(name: "Blueprint", paper: "#1c49ad", font: "mono", spacing: .compact, style: .lined),
                      Theme(name: "Ink", paper: "#141416", font: "serif", spacing: .roomy),
                      Theme(name: "Rose", paper: "#f4c4d0", font: "serif", style: .cards),
                      Theme(name: "Moss", paper: "#234a3a", font: "rounded", style: .cards)]
    static let fonts = [("System", "system"), ("Serif", "serif"), ("Round", "rounded"), ("Mono", "mono")]
}

/// The colours a single note can have.
enum NoteColour: String, CaseIterable {
    case yellow, rose, sky, plum
    var name: String { rawValue.capitalized }
    var rgb: RGB { RGB(["#ffe45c", "#f4c4d0", "#a9d6f5", "#54336b"][Self.allCases.firstIndex(of: self)!])! }
}

/// A colour as three numbers, for working out what is readable.
struct RGB: Equatable {
    var r: Double, g: Double, b: Double
    init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    init(white: Double) { self.init(white, white, white) }
    init?(_ hex: String) {
        guard hex.count == 7, hex.hasPrefix("#"), let n = Int(hex.dropFirst(), radix: 16) else { return nil }
        self.init(Double(n >> 16) / 255, Double(n >> 8 & 255) / 255, Double(n & 255) / 255)
    }
    init?(_ colour: NSColor) {
        guard let c = colour.usingColorSpace(.sRGB) else { return nil }
        self.init(c.redComponent, c.greenComponent, c.blueComponent)
    }
    var hex: String { "#" + [r, g, b].map { String(format: "%02x", Int((min(1, max(0, $0)) * 255).rounded())) }.joined() }
    var colour: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
    func mixed(_ other: RGB, _ part: Double) -> RGB { RGB(r + (other.r - r) * part, g + (other.g - g) * part, b + (other.b - b) * part) }

    private var luminance: Double {
        let f = { (v: Double) in v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b)
    }
    /// From 1 (the same) to 21 (black on white). Small text needs 4.5.
    func contrast(_ other: RGB) -> Double { let a = luminance, b = other.luminance; return (max(a, b) + 0.05) / (min(a, b) + 0.05) }
    /// True when light text reads better on this colour.
    var isDark: Bool { contrast(RGB(white: 1)) > contrast(RGB(white: 0)) }
}

/// Views that keep fonts of their own.
protocol Restyled: NSView { func restyle() }

/// The current fonts, sizes and colours. The colours are worked out when they are drawn,
/// so views only need to redraw after a change.
enum Look {
    private(set) static var theme = Theme.plain, coloursNotes = false

    // MARK: Sizes

    private(set) static var size: CGFloat = 15, line: CGFloat = 22, row: CGFloat = 28, gap: CGFloat = 12
    static let inner: CGFloat = 12
    static var isCards: Bool { theme.style == .cards }
    static var outer: CGFloat { isCards ? 10 : 8 }
    static var codeLine: CGFloat { line - 3 }

    // MARK: Fonts

    private static var faces: [String: NSFont] = [:]
    static var font: NSFont { face(size) }
    static var mono: NSFont { NSFont.monospacedSystemFont(ofSize: max(12, size - 2), weight: .regular) }
    static func face(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        let key = "\(size) \(weight.rawValue)"
        if let known = faces[key] { return known }
        let font = make(theme.font, size, weight)
        faces[key] = font
        return font
    }
    static func make(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        let system = NSFont.systemFont(ofSize: size, weight: weight)
        let designs: [String: NSFontDescriptor.SystemDesign] = ["serif": .serif, "rounded": .rounded, "mono": .monospaced]
        if name == "system" { return system }
        if let design = designs[name] { return system.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: size) } ?? system }
        let isBold = weight.rawValue > NSFont.Weight.medium.rawValue, fonts = NSFontManager.shared
        // A font that is no longer installed falls back to the system font.
        return (isBold ? fonts.font(withFamily: name, traits: .boldFontMask, weight: 9, size: size) : nil) ?? fonts.font(withFamily: name, traits: [], weight: 5, size: size) ?? system
    }
    /// The same font with digits of equal width, so numbers line up in tables.
    static func digits(_ font: NSFont) -> NSFont {
        let d = font.fontDescriptor.addingAttributes([.featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType, .selectorIdentifier: kMonospacedNumbersSelector]]])
        return NSFont(descriptor: d, size: font.pointSize) ?? font
    }

    private static var nudges: [String: CGFloat] = [:]
    /// Text views and plain drawing place some fonts one point apart. This is how much lower a text view puts the words,
    /// measured once per font, so text stays still when a cell or note becomes active.
    static func nudge(_ font: NSFont) -> CGFloat {
        let key = "\(font.fontName) \(font.pointSize) \(line)"
        if let known = nudges[key] { return known }
        let sample = NSAttributedString(string: "H", attributes: [.font: font, .foregroundColor: NSColor.black, .paragraphStyle: TextStyler.paragraph()])
        let storage = NSTextContentStorage(), layout = NSTextLayoutManager(), box = NSTextContainer(size: NSSize(width: 100, height: 100))
        box.lineFragmentPadding = 0
        storage.addTextLayoutManager(layout); layout.textContainer = box; storage.attributedString = sample
        layout.ensureLayout(for: layout.documentRange)
        let plain = lowest { _ in sample.draw(with: NSRect(x: 0, y: 0, width: 50, height: 60), options: [.usesLineFragmentOrigin]) }
        let view = lowest { c in layout.enumerateTextLayoutFragments(from: layout.documentRange.location) { $0.draw(at: $0.layoutFragmentFrame.origin, in: c); return false } }
        let found = plain.flatMap { p in view.map { CGFloat($0 - p) / 2 } } ?? 0
        nudges[key] = found
        return found
    }
    /// The lowest row with ink, at two rows per point.
    private static func lowest(_ draw: (CGContext) -> Void) -> Int? {
        guard let c = CGContext(data: nil, width: 60, height: 120, bitsPerComponent: 8, bytesPerRow: 60 * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.translateBy(x: 0, y: 120); c.scaleBy(x: 2, y: -2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        draw(c)
        NSGraphicsContext.restoreGraphicsState()
        guard let pixels = c.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        return (0..<120).last { y in (0..<60).contains { pixels[(y * 60 + $0) * 4 + 3] > 120 } }
    }

    // MARK: Colours

    static let darkInk = RGB(white: 0.1), lightInk = RGB(white: 0.95)
    /// Ink for light and for dark paper, and the weakest it may be for small text.
    private struct Side { var ink: RGB; var weakest: Double; var box: RGB }
    private static var light = Side(ink: darkInk, weakest: 0.6, box: darkInk), dark = Side(ink: lightInk, weakest: 0.6, box: lightInk)
    private(set) static var transparency = 0.0

    static func isDark(_ appearance: NSAppearance) -> Bool { appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    private static func side(_ a: NSAppearance) -> Side { isDark(a) ? dark : light }
    /// For lines and shapes.
    static func ink(_ alpha: CGFloat) -> NSColor { NSColor(name: nil) { side($0).ink.colour.withAlphaComponent(alpha) } }
    /// For text that steps back a little, but never so far that it is hard to read.
    static func soft(_ alpha: CGFloat) -> NSColor { NSColor(name: nil) { let s = side($0); return s.ink.colour.withAlphaComponent(max(alpha, s.weakest)) } }
    /// The background of cards, code blocks and the active cell.
    static let box = NSColor(name: nil) { side($0).box.colour.withAlphaComponent(boxPart) }
    static let boxPart = 0.08
    static let text = ink(1), quiet = soft(0.74), faint = ink(0.14), wash = ink(0.07)
    static let paper = NSColor(name: nil) { paperRGB(dark: isDark($0)).colour }
    static let match = NSColor(name: nil) { isDark($0) ? NSColor(srgbRed: 0.62, green: 0.47, blue: 0, alpha: 0.65) : NSColor(srgbRed: 1, green: 0.66, blue: 0.1, alpha: 0.5) }
    static let selection = NSColor(name: nil) { a in theme.paper == nil ? .selectedTextBackgroundColor : side(a).ink.colour.withAlphaComponent(0.25) }

    static func paperRGB(_ theme: Theme = theme, dark: Bool) -> RGB { theme.paper.flatMap { RGB($0) } ?? RGB(white: dark ? 0.13 : 0.992) }
    /// Fixed paper decides by itself whether text is light or dark. Plain paper follows the Mac.
    static func appearance(_ note: NoteColour? = nil) -> NSAppearance? {
        guard let paper = note?.rgb ?? theme.paper.flatMap({ RGB($0) }) else { return nil }
        return NSAppearance(named: paper.isDark ? .darkAqua : .aqua)
    }

    // MARK: Changing it

    static func use(_ new: Theme, coloursNotes colours: Bool) {
        theme = new; coloursNotes = colours; faces = [:]
        (size, line, gap, row) = switch new.spacing { case .compact: (13, 20, 7, 24); case .normal: (15, 22, 12, 28); case .roomy: (17, 27, 17, 34) }
        light = side(dark: false); dark = side(dark: true)
        let clear = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 0 : min(1, max(0, new.clear))
        transparency = clear * clearest(new)
    }

    /// Every colour text can sit on in this theme, for light or for dark paper.
    static func papers(dark: Bool) -> [RGB] {
        var list = theme.paper == nil || paperRGB(dark: dark).isDark == dark ? [paperRGB(dark: dark)] : []
        if coloursNotes { list += NoteColour.allCases.map(\.rgb).filter { $0.isDark == dark } }
        return list
    }
    private static func side(dark: Bool) -> Side {
        let papers = papers(dark: dark)
        // Paper in the middle between light and dark needs pure black or white.
        let ink = papers.allSatisfy { $0.contrast(dark ? lightInk : darkInk) >= 7 } ? (dark ? lightInk : darkInk) : RGB(white: dark ? 1 : 0)
        // Text also sits on cards and code blocks. They move towards the ink, or away from it when that would be hard to read.
        let box = papers.allSatisfy { $0.mixed(ink, boxPart).contrast(ink) >= 4.5 } ? ink : RGB(white: dark ? 0 : 1)
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast { return Side(ink: RGB(white: dark ? 1 : 0), weakest: 1, box: box) }
        let grounds = papers.flatMap { [$0, $0.mixed(box, boxPart)] }
        let weakest = stride(from: 0.5, to: 1, by: 0.02).first { a in grounds.allSatisfy { $0.mixed(ink, a).contrast($0) >= 4.5 } } ?? 1
        return Side(ink: ink, weakest: weakest, box: box)
    }
    static func inkRGB(dark: Bool) -> RGB { dark ? self.dark.ink : light.ink }
    static func boxRGB(dark: Bool) -> RGB { dark ? self.dark.box : light.box }

    /// How clear the paper can get before text over the worst possible wallpaper is hard to read.
    static func clearest(_ theme: Theme) -> Double {
        let both = theme.paper == nil ? [false, true] : [paperRGB(theme, dark: false).isDark]
        return both.map { isDark in
            let paper = paperRGB(theme, dark: isDark), ink = inkRGB(dark: isDark), box = boxRGB(dark: isDark)
            let isReadable = { (t: Double) in
                [0.0, 1].allSatisfy { let ground = paper.mixed(RGB(white: $0), t); return ground.mixed(box, theme.style == .cards ? boxPart : 0).contrast(ink) >= 4.5 }
            }
            return stride(from: 0.4, to: 0, by: -0.01).first(where: isReadable) ?? 0
        }.min() ?? 0
    }

    /// The paper behind a view: that of a coloured note, or of the pad.
    static func solid(behind view: NSView) -> NSColor {
        var v: NSView? = view
        while let now = v {
            if let note = now as? NoteView, let tint = note.tint { return tint.rgb.colour }
            if let sheet = now as? SheetView { return sheet.tint?.rgb.colour ?? paper }
            v = now.superview
        }
        return paper
    }
    static func restyle(_ view: NSView) {
        (view as? Restyled)?.restyle()
        view.needsDisplay = true; view.needsLayout = true
        view.subviews.forEach(restyle)
    }
}
