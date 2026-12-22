import AppKit

/// Formats Markdown inside a text view. The symbols stay in the text but shrink to nothing,
/// except on the line being edited.
enum TextStyler {
    /// A box, dot or bar to draw beside a line.
    struct Mark: Equatable {
        enum Kind: Equatable { case check(Bool), bullet, quote }
        var kind: Kind
        var line: NSRange
        var prefix: NSRange
        var depth: Int
    }

    /// Above this length only the plain look is applied, so typing stays quick.
    static let limit = 40_000

    static var base: [NSAttributedString.Key: Any] { [.font: Look.font, .foregroundColor: Look.text, .paragraphStyle: paragraph()] }
    private static let hidden: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 0.01), .foregroundColor: NSColor.clear]

    static func paragraph(first: CGFloat = 0, rest: CGFloat = 0, spacing: CGFloat = 0, line: CGFloat = Look.line) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = line; p.maximumLineHeight = line
        p.firstLineHeadIndent = first; p.headIndent = rest
        p.paragraphSpacing = spacing
        return p
    }

    static func style(_ storage: NSTextStorage, active: NSRange?, terms: [String]) -> [Mark] {
        let text = storage.string as NSString, all = NSRange(location: 0, length: text.length)
        var marks: [Mark] = []
        storage.beginEditing()
        defer { storage.endEditing() }
        storage.setAttributes(base, range: all)
        guard text.length <= limit else { return [] }
        var at = 0
        while at < text.length {
            var end = 0, next = 0
            text.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: at, length: 0))
            let line = NSRange(location: at, length: end - at), full = NSRange(location: at, length: next - at)
            let isActive = active.map { $0.location <= end && NSMaxRange($0) >= at } ?? false
            if let mark = styleLine(storage, text.substring(with: line), line, full, isActive) { marks.append(mark) }
            at = next
        }
        highlight(terms, in: storage)
        return marks
    }

    private static func highlight(_ terms: [String], in s: NSMutableAttributedString) {
        let text = s.string as NSString
        for term in terms {
            var from = 0
            while from < text.length {
                let r = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: NSRange(location: from, length: text.length - from))
                guard r.length > 0 else { break }
                s.addAttribute(.backgroundColor, value: Look.match, range: r)
                from = NSMaxRange(r)
            }
        }
    }

    // MARK: Table cells

    /// Where a link in a drawn cell leads. The usual link attribute would change its colour.
    static let cellLink = NSAttributedString.Key("cellLink")

    static func cellBase(header: Bool, align: NSTextAlignment) -> [NSAttributedString.Key: Any] {
        let p = paragraph().mutableCopy() as! NSMutableParagraphStyle
        p.alignment = align
        return [.font: Look.digits(Look.face(Look.size, header ? .semibold : .regular)), .foregroundColor: Look.text, .paragraphStyle: p]
    }
    /// A cell has bold, links and so on, but no lists or headings.
    static func styleCell(_ s: NSMutableAttributedString, header: Bool, align: NSTextAlignment, active: Bool, terms: [String]) {
        s.beginEditing()
        s.setAttributes(cellBase(header: header, align: align), range: NSRange(location: 0, length: s.length))
        styleSpans(s, s.string, at: 0, active, link: cellLink)
        highlight(terms, in: s)
        s.endEditing()
    }

    private static func styleLine(_ s: NSTextStorage, _ line: String, _ range: NSRange, _ full: NSRange, _ active: Bool) -> Mark? {
        var mark: Mark?, faded = false
        if let h = Markdown.heading(line) {
            let size = Look.size * [1.4, 1.2, 1.07][h.level - 1]
            s.addAttributes([.font: Look.face(size, .semibold), .paragraphStyle: paragraph(line: (size * 1.42).rounded())], range: full)
            let symbols = NSRange(location: range.location, length: h.length)
            s.addAttributes(active ? [.foregroundColor: Look.ink(0.4)] : hidden, range: symbols)
        } else if let p = Markdown.prefix(of: line) {
            let prefix = NSRange(location: range.location, length: p.length), depth = CGFloat(p.depth)
            switch p.kind {
            case .check(let done):
                let x = 26 + depth * 22
                s.addAttribute(.paragraphStyle, value: paragraph(first: x, rest: x, spacing: Look.row - Look.line), range: full)
                if done {
                    faded = true
                    s.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: Look.ink(0.6)],
                                    range: NSRange(location: NSMaxRange(prefix), length: range.length - p.length))
                }
                mark = Mark(kind: .check(done), line: range, prefix: prefix, depth: p.depth)
            case .bullet:
                let x = 16 + depth * 18
                s.addAttribute(.paragraphStyle, value: paragraph(first: x, rest: x), range: full)
                mark = Mark(kind: .bullet, line: range, prefix: prefix, depth: p.depth)
            case .quote:
                s.addAttribute(.paragraphStyle, value: paragraph(first: 14, rest: 14), range: full)
                faded = true
                mark = Mark(kind: .quote, line: range, prefix: prefix, depth: 0)
            case .number:
                let number = (line as NSString).substring(to: p.length)
                s.addAttribute(.paragraphStyle, value: paragraph(rest: (number as NSString).size(withAttributes: [.font: Look.font]).width), range: full)
            }
            if p.isHidden { s.addAttributes(hidden, range: prefix) }
            if faded { s.addAttribute(.foregroundColor, value: Look.soft(0.66), range: NSRange(location: NSMaxRange(prefix), length: range.length - p.length)) }
        } else if line.hasPrefix("|") {
            // The start of a table. It becomes a real one after Return.
            s.addAttribute(.font, value: Look.mono, range: range)
        }
        styleSpans(s, line, at: range.location, active, link: .link)
        return mark
    }

    private static func styleSpans(_ s: NSMutableAttributedString, _ line: String, at start: Int, _ active: Bool, link: NSAttributedString.Key) {
        for span in Markdown.spans(line) {
            let shift = { (r: NSRange) in NSRange(location: r.location + start, length: r.length) }
            let content = shift(span.content)
            switch span.kind {
            case .bold: addTrait(.boldFontMask, s, content)
            case .italic: addTrait(.italicFontMask, s, content)
            case .strike: s.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: content)
            case .code: s.addAttributes([.font: Look.mono.withSize(Look.mono.pointSize + 0.5), .backgroundColor: Look.ink(0.1)], range: content)
            case .link(let target):
                s.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: content)
                // While a line is being edited, a click places the cursor instead of opening the link.
                if !active, let url = Markdown.safeURL(target) { s.addAttribute(link, value: url, range: content) }
            }
            for m in span.marks { s.addAttributes(active ? [.foregroundColor: Look.ink(0.4)] : hidden, range: shift(m)) }
        }
    }

    private static func slanted(_ font: NSFont) -> NSFont {
        var lean = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
        return CTFontCreateCopyWithAttributes(font, font.pointSize, &lean, nil) as NSFont
    }
    private static func addTrait(_ trait: NSFontTraitMask, _ s: NSMutableAttributedString, _ range: NSRange) {
        s.enumerateAttribute(.font, in: range) { font, r, _ in
            guard let font = font as? NSFont, font.pointSize > 1 else { return }
            let new = NSFontManager.shared.convert(font, toHaveTrait: trait), has = new.fontDescriptor.symbolicTraits
            s.addAttribute(.font, value: new, range: r)
            // Some fonts have no italic or bold of their own.
            if trait == .italicFontMask, !has.contains(.italic) { s.addAttribute(.font, value: slanted(font), range: r) }
            if trait == .boldFontMask, !has.contains(.bold), new.fontName == font.fontName { s.addAttribute(.strokeWidth, value: -3.5, range: r) }
        }
    }
}
