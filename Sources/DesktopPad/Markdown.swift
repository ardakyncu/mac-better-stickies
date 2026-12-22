import Foundation

/// The parts of a note that get their own view. Checklists, lists and headings stay inside the text.
enum Segment: Equatable {
    case text(String)
    case code(language: String, String)
    case image(alt: String, file: String)
    /// Kept exactly as written until the table is edited.
    case table(String)
}

enum Markdown {
    // MARK: Splitting a note into parts and back

    static func split(_ body: String) -> [Segment] {
        guard body.contains("```") || body.contains("](images/") || body.contains("|") else { return [.text(body)] }
        let lines = body.components(separatedBy: "\n")
        var out: [Segment] = [], text: [String] = [], i = 0
        func flush() { if !text.isEmpty { out.append(.text(text.joined(separator: "\n"))); text = [] } }
        while i < lines.count {
            if let open = fence(lines[i]), let end = lines[(i + 1)...].firstIndex(of: open.ticks) {
                flush()
                out.append(.code(language: open.language, lines[(i + 1)..<end].joined(separator: "\n")))
                i = end + 1
            } else if let image = image(lines[i]) {
                flush()
                out.append(image)
                i += 1
            } else if let length = Table.length(lines, at: i) {
                flush()
                out.append(.table(lines[i..<(i + length)].joined(separator: "\n")))
                i += length
            } else {
                text.append(lines[i])
                i += 1
            }
        }
        flush()
        return out
    }

    static func join(_ segments: [Segment]) -> String { segments.map(source).joined(separator: "\n") }

    /// Leaves a blank line between a table and the text after it.
    static func spaced(_ segments: [Segment]) -> [Segment] {
        segments.enumerated().map { i, segment in
            guard case .table(let source) = segment, i + 1 < segments.count, !source.hasSuffix("\n") else { return segment }
            return .table(source + "\n")
        }
    }

    static func source(_ segment: Segment) -> String {
        switch segment {
        case .text(let text), .table(let text): return text
        case .image(let alt, let file): return "![\(alt)](images/\(file))"
        case .code(let language, let code):
            // A fence longer than any inside the code keeps code that contains fences in one piece.
            var ticks = "```"
            let lines = code.components(separatedBy: "\n")
            while lines.contains(ticks) { ticks += "`" }
            return ticks + language + "\n" + (code.isEmpty ? "" : code + "\n") + ticks
        }
    }

    /// An opening code fence such as ``` or ```swift.
    static func fence(_ line: String) -> (ticks: String, language: String)? {
        guard line.hasPrefix("```") else { return nil }
        let ticks = String(line.prefix { $0 == "`" }), language = String(line.dropFirst(ticks.count))
        guard language.count <= 24, language.allSatisfy({ $0.isLetter || $0.isNumber || "+-#._".contains($0) }) else { return nil }
        return (ticks, language)
    }

    private static let imageLine = try! NSRegularExpression(pattern: #"^!\[([^\]\n]*)\]\(images/([0-9A-Fa-f-]{36}\.[a-z]{3,4})\)$"#)

    /// The image files a note shows.
    static func images(in body: String) -> [String] {
        guard body.contains("](images/") else { return [] }
        return split(body).compactMap { if case .image(_, let file) = $0 { return file } else { return nil } }
    }
    private static func image(_ line: String) -> Segment? {
        guard line.hasPrefix("!["), let m = imageLine.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count)) else { return nil }
        let s = line as NSString
        return .image(alt: s.substring(with: m.range(at: 1)), file: s.substring(with: m.range(at: 2)))
    }

    // MARK: Line starts

    /// The hidden start of a list, checklist or quote line.
    struct Prefix: Equatable {
        enum Kind: Equatable { case check(Bool), bullet, quote, number(Int) }
        var kind: Kind
        /// In UTF-16 units, counted from the start of the line, indent included.
        var length: Int
        var indent: String
        var depth: Int { min(indent.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2, 6) }
        /// Numbers stay visible; the other starts are drawn as a box, a dot or a bar.
        var isHidden: Bool { if case .number = kind { return false } else { return true } }
        /// What the next line starts with after Return.
        var next: String {
            switch kind {
            case .check: return indent + "- [ ] "
            case .bullet: return indent + "- "
            case .quote: return "> "
            case .number(let n): return indent + "\(n + 1). "
            }
        }
    }

    private static let start = try! NSRegularExpression(pattern: #"^([ \t]*)(?:[-*+] \[([ xX])\](?: |$)|([-*+]) |(\d{1,9})[.)] )|^> ?"#)

    static func prefix(of line: String) -> Prefix? {
        let s = line as NSString
        guard let m = start.firstMatch(in: line, range: NSRange(location: 0, length: s.length)) else { return nil }
        let indent = m.range(at: 1).location == NSNotFound ? "" : s.substring(with: m.range(at: 1))
        let kind: Prefix.Kind
        if m.range(at: 2).location != NSNotFound { kind = .check(s.substring(with: m.range(at: 2)) != " ") }
        else if m.range(at: 3).location != NSNotFound { kind = .bullet }
        else if m.range(at: 4).location != NSNotFound { kind = .number(Int(s.substring(with: m.range(at: 4))) ?? 1) }
        else { kind = .quote }
        return Prefix(kind: kind, length: m.range.length, indent: indent)
    }

    private static let heading = try! NSRegularExpression(pattern: #"^(#{1,3}) +(?=\S)"#)

    static func heading(_ line: String) -> (level: Int, length: Int)? {
        guard line.hasPrefix("#"), let m = heading.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count)) else { return nil }
        return (m.range(at: 1).length, m.range.length)
    }

    private static let looseCheck = try! NSRegularExpression(pattern: #"^([ \t]*)(?:[-*+] )?\[([ xX]?)\] "#, options: .anchorsMatchLines)

    /// Turns the short forms people type or paste, such as "[] milk", into "- [ ] milk".
    static func tidyChecks(_ text: String) -> String {
        let s = NSMutableString(string: text)
        for m in looseCheck.matches(in: text, range: NSRange(location: 0, length: s.length)).reversed() {
            let mark = s.substring(with: m.range(at: 2)).lowercased() == "x" ? "x" : " "
            s.replaceCharacters(in: m.range, with: s.substring(with: m.range(at: 1)) + "- [\(mark)] ")
        }
        return s as String
    }

    // MARK: Inside a line

    struct Span: Equatable {
        enum Kind: Equatable { case code, bold, italic, strike, link(String) }
        var kind: Kind
        var content: NSRange
        /// The symbols on both sides.
        var marks: [NSRange]
    }

    private static let inlineCode = try! NSRegularExpression(pattern: "`([^`\\n]+)`")
    private static let link = try! NSRegularExpression(pattern: #"\[([^\]\[\n]+)\]\(([^\s()]+(?:\([^\s()]*\)[^\s()]*)*)\)"#)
    private static let bareLink = try! NSRegularExpression(pattern: #"https?://[^\s<>"'`]*[^\s<>"'`.,;:!?)\]]"#)
    private static let pairs: [(NSRegularExpression, Span.Kind)] = {
        let list: [(String, Span.Kind)] = [
            (#"\*\*(?=\S)(.+?)(?<=\S)\*\*"#, .bold),
            (#"(?<![\w_])__(?=\S)(.+?)(?<=\S)__(?![\w_])"#, .bold),
            (#"(?<![\w*])\*(?=[^\s*])([^*\n]*(?:\*\*[^*\n]+\*\*[^*\n]*)*)(?<=\S)\*(?![\w*])"#, .italic),
            (#"(?<![\w_])_(?=[^\s_])([^_\n]*(?:__[^_\n]+__[^_\n]*)*)(?<=\S)_(?![\w_])"#, .italic),
            (#"~~(?=\S)(.+?)(?<=\S)~~"#, .strike)
        ]
        return list.map { (try! NSRegularExpression(pattern: $0.0), $0.1) }
    }()

    static func spans(_ line: String) -> [Span] {
        guard line.contains(where: { "`*_~[:".contains($0) }) else { return [] }
        let s = line as NSString, whole = NSRange(location: 0, length: s.length)
        var out: [Span] = [], taken: [NSRange] = []
        let isFree = { (r: NSRange) in !taken.contains { NSIntersectionRange($0, r).length > 0 } }
        func sides(_ all: NSRange, _ inner: NSRange) -> [NSRange] {
            [NSRange(location: all.location, length: inner.location - all.location), NSRange(location: NSMaxRange(inner), length: NSMaxRange(all) - NSMaxRange(inner))]
        }
        for m in inlineCode.matches(in: line, range: whole) {
            out.append(Span(kind: .code, content: m.range(at: 1), marks: sides(m.range, m.range(at: 1))))
            taken.append(m.range)
        }
        for m in link.matches(in: line, range: whole) where isFree(m.range) {
            let marks = sides(m.range, m.range(at: 1))
            out.append(Span(kind: .link(s.substring(with: m.range(at: 2))), content: m.range(at: 1), marks: marks))
            taken += marks
        }
        for m in bareLink.matches(in: line, range: whole) where isFree(m.range) {
            out.append(Span(kind: .link(s.substring(with: m.range)), content: m.range, marks: []))
            taken.append(m.range)
        }
        for (regex, kind) in pairs {
            for m in regex.matches(in: line, range: whole) {
                let marks = sides(m.range, m.range(at: 1))
                if marks.allSatisfy(isFree) { out.append(Span(kind: kind, content: m.range(at: 1), marks: marks)); taken += marks }
            }
        }
        return out
    }

    /// Only web and mail links open. A pasted note must not be able to open files or start apps.
    static func safeURL(_ text: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return nil }
        return url
    }

    /// A line without its Markdown symbols.
    static func plain(_ line: String) -> String {
        var text = line
        if let p = prefix(of: text), p.isHidden { text = (text as NSString).substring(from: p.length) } else if let h = heading(text) { text = (text as NSString).substring(from: h.length) }
        return unmarked(text)
    }

    /// Without the marks for bold, links and so on. Table cells have no other formatting.
    static func unmarked(_ text: String) -> String {
        let s = NSMutableString(string: text)
        for r in spans(text).flatMap(\.marks).sorted(by: { $0.location > $1.location }) { s.deleteCharacters(in: r) }
        return (s as String).trimmingCharacters(in: .whitespaces)
    }
}
