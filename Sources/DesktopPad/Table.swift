import AppKit

/// A Markdown table. The first row holds the column names.
struct Table: Equatable {
    enum Summary: String, CaseIterable {
        case total, average, count, none
        var name: String { self == .none ? "No total" : rawValue.capitalized }
    }

    private(set) var rows: [[String]]
    /// The dashes under the column names, kept as written. They may set an alignment.
    private var dashes: [String]
    var summary = Summary.total
    /// A blank line after the table keeps other Markdown apps from reading the next text as a row.
    var isSpaced = false

    var columns: Int { rows[0].count }
    var isBlank: Bool { rows.allSatisfy(Self.isBlank) }
    static func isBlank(_ row: [String]) -> Bool { row.allSatisfy { $0.allSatisfy(\.isWhitespace) } }

    init(rows: [[String]]) {
        self.rows = rows.isEmpty ? [[""]] : rows
        dashes = []
        square()
    }
    static func empty(names: [String] = ["", ""], rows: Int = 2) -> Table { Table(rows: [names] + Array(repeating: names.map { _ in "" }, count: rows)) }

    private mutating func square() {
        let width = max(1, rows.map(\.count).max() ?? 1)
        for i in rows.indices { rows[i] += Array(repeating: "", count: width - rows[i].count) }
        if dashes.count < width { dashes += Array(repeating: "---", count: width - dashes.count) }
    }

    // MARK: Markdown

    /// Cells of one line, or nil when it has no column line. "\|" is a line that belongs to the text.
    static func cells(_ line: String) -> [String]? {
        guard line.contains("|") else { return nil }
        let text = Array(line.trimmingCharacters(in: .whitespaces))
        var out = [""], i = 0, bars = 0, endsWithBar = false
        while i < text.count {
            endsWithBar = false
            if text[i] == "\\", i + 1 < text.count, text[i + 1] == "|" { out[out.count - 1] += "|"; i += 2; continue }
            if text[i] == "|" { bars += 1; endsWithBar = true; out.append("") } else { out[out.count - 1].append(text[i]) }
            i += 1
        }
        guard bars > 0 else { return nil }
        if text[0] == "|" { out.removeFirst() }
        if endsWithBar, !out.isEmpty { out.removeLast() }
        return out.isEmpty ? nil : out.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func isDashes(_ cell: String) -> Bool {
        var c = cell[...]
        if c.first == ":" { c.removeFirst() }
        if c.last == ":" { c.removeLast() }
        return !c.isEmpty && c.allSatisfy { $0 == "-" }
    }
    private static func summary(_ line: String) -> Summary? {
        guard line.hasPrefix("<!-- total: "), line.hasSuffix(" -->") else { return nil }
        return Summary(rawValue: String(line.dropFirst(12).dropLast(4)))
    }

    /// How many lines the table starting at line `i` takes, or nil when there is none.
    static func length(_ lines: [String], at i: Int) -> Int? {
        guard i + 1 < lines.count, lines[i].contains("|"), lines[i + 1].contains("|"), let under = cells(lines[i + 1]), under.allSatisfy(isDashes),
              let names = cells(lines[i]), names.count == under.count else { return nil }
        let framed = lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|")
        var end = i + 2
        while end < lines.count, framed ? lines[end].trimmingCharacters(in: .whitespaces).hasPrefix("|") : true, cells(lines[end]) != nil { end += 1 }
        if end < lines.count, summary(lines[end]) != nil { end += 1 }
        if end + 1 < lines.count, lines[end].isEmpty { end += 1 }
        return end - i
    }

    init?(source: String) {
        let lines = source.components(separatedBy: "\n")
        guard Self.length(lines, at: 0) != nil, let names = Self.cells(lines[0]), let under = Self.cells(lines[1]) else { return nil }
        rows = [names]; dashes = under
        for line in lines.dropFirst(2) {
            if let s = Self.summary(line) { summary = s } else if let row = Self.cells(line) { rows.append(row) }
        }
        isSpaced = source.hasSuffix("\n")
        square()
    }

    var source: String {
        let line = { (cells: [String]) in "| " + cells.map { Self.oneLine($0).replacingOccurrences(of: "|", with: "\\|") }.joined(separator: " | ") + " |" }
        var out = [line(rows[0]), line(dashes)] + rows.dropFirst().map(line)
        if summary != .total { out.append("<!-- total: \(summary.rawValue) -->") }
        return out.joined(separator: "\n") + (isSpaced ? "\n" : "")
    }
    static func oneLine(_ text: String) -> String { text.components(separatedBy: .newlines).joined(separator: " ") }

    // MARK: Changes

    mutating func set(_ row: Int, _ column: Int, _ text: String) { rows[row][column] = text }
    mutating func addRow(at i: Int) { rows.insert(Array(repeating: "", count: columns), at: i) }
    mutating func addColumn(at i: Int) {
        for r in rows.indices { rows[r].insert("", at: i) }
        dashes.insert("---", at: i)
    }
    mutating func removeRow(_ i: Int) { rows.remove(at: i) }
    mutating func removeColumn(_ i: Int) {
        for r in rows.indices { rows[r].remove(at: i) }
        dashes.remove(at: i)
    }
    /// Writes a block of cells, growing the table where needed.
    mutating func paste(_ block: [[String]], row: Int, column: Int) {
        for (r, cells) in block.enumerated() {
            if row + r >= rows.count { addRow(at: rows.count) }
            for (c, text) in cells.enumerated() {
                while column + c >= columns { addColumn(at: columns) }
                rows[row + r][column + c] = Self.oneLine(text)
            }
        }
    }
    /// Sorts by one column, or the other way round when it is already sorted. Empty cells stay last.
    mutating func sort(by column: Int, locale: Locale = .current) {
        let body = Array(rows.dropFirst()), values = numbers(in: column, locale: locale)?.map(\.?.value)
        let full = body.indices.filter { !Self.isBlank([body[$0][column]]) }, blank = body.indices.filter { Self.isBlank([body[$0][column]]) }
        let order = { (a: Int, b: Int) -> ComparisonResult in
            if let x = values?[a], let y = values?[b] { return x == y ? .orderedSame : x < y ? .orderedAscending : .orderedDescending }
            return Markdown.unmarked(body[a][column]).compare(Markdown.unmarked(body[b][column]), options: [.caseInsensitive, .numeric], locale: locale)
        }
        let up = full.sorted { let o = order($0, $1); return o == .orderedSame ? $0 < $1 : o == .orderedAscending }
        let isUp = zip(full, full.dropFirst()).allSatisfy { order($0, $1) != .orderedDescending }
        let next = isUp ? full.sorted { let o = order($0, $1); return o == .orderedSame ? $0 < $1 : o == .orderedDescending } : up
        rows = [rows[0]] + (next + blank).map { body[$0] }
    }

    // MARK: Numbers

    struct Number: Equatable {
        var value: Decimal
        var decimals: Int
        /// The decimal sign this cell proves is in use, if it does.
        var decimal: Character?
        var group: Character?
        var prefix = "", suffix = ""
    }

    private static let shape = try! NSRegularExpression(pattern: #"^([-−+(]?)((?:[€$£₺¥]|TL|TRY|USD|EUR|GBP|CHF)?\s*)([-−]?)(\d[\d.,\s'’]*|[.,]\d+)((?:[€$£₺¥%]|TL|TRY|USD|EUR|GBP|CHF)?)(\)?)$"#)

    /// Reads 1,234.50 and 1.234,50 alike. `decimal` settles cases such as 1.234 that could mean either.
    static func number(_ text: String, decimal fallback: Character) -> Number? {
        let text = Markdown.unmarked(text), s = text as NSString
        guard let first = text.unicodeScalars.first, !CharacterSet.lowercaseLetters.contains(first),
              let m = shape.firstMatch(in: text, range: NSRange(location: 0, length: s.length)) else { return nil }
        let part = { (i: Int) in s.substring(with: m.range(at: i)) }
        guard (part(1) == "(") == (part(6) == ")") else { return nil }
        let raw = part(4), digits = raw.trimmingCharacters(in: .whitespaces)
        let marks = digits.filter { !$0.isNumber }
        var sign: Character?, proven: Character?
        if marks.contains("."), marks.contains(",") {
            sign = marks.last; proven = sign
        } else if let mark = marks.last(where: { $0 == "." || $0 == "," }) {
            let sides = digits.split(separator: mark, omittingEmptySubsequences: false)
            if sides.count == 2 {
                let whole = sides[0].filter(\.isNumber)
                let either = sides[1].count == 3 && (1...3).contains(whole.count) && whole != "0" && whole.count == sides[0].count
                if !either { sign = mark; proven = mark } else if fallback == mark { sign = mark }
            }
        }
        var whole = digits, fraction = ""
        if let sign {
            guard digits.filter({ $0 == sign }).count == 1, let at = digits.firstIndex(of: sign) else { return nil }
            whole = String(digits[..<at]); fraction = String(digits[digits.index(after: at)...])
        }
        guard fraction.allSatisfy(\.isNumber) else { return nil }
        let separators = Set(whole.filter { !$0.isNumber })
        guard separators.count <= 1 else { return nil }
        if let g = separators.first {
            let groups = whole.split(separator: g, omittingEmptySubsequences: false)
            guard (1...3).contains(groups[0].count), groups.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
        }
        whole = whole.filter(\.isNumber)
        // Codes and phone numbers such as 0532 are not amounts.
        guard whole.count <= 1 || !whole.hasPrefix("0"), whole.count + fraction.count <= 30,
              let value = Decimal(string: (whole.isEmpty ? "0" : whole) + "." + (fraction.isEmpty ? "0" : fraction), locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        let gap = String(raw.reversed().prefix { $0.isWhitespace }), isNegative = ["-", "−", "("].contains(part(1)) || !part(3).isEmpty
        return Number(value: isNegative ? -value : value, decimals: fraction.count, decimal: proven, group: separators.first,
                      prefix: part(2), suffix: part(5).isEmpty ? "" : gap + part(5))
    }

    /// The numbers in a column with nil for empty cells, or nil when it holds anything else.
    func numbers(in column: Int, locale: Locale = .current) -> [Number?]? {
        let sign = locale.decimalSeparator?.first ?? "."
        // A sign on its own is a number somebody is still typing.
        let cells = rows.dropFirst().map { row -> String in let t = row[column].trimmingCharacters(in: .whitespaces); return ["-", "−", "+", "€", "$", "£", "₺", "¥"].contains(t) ? "" : t }
        func read(_ sign: Character) -> [Number?]? {
            var out: [Number?] = []
            for cell in cells {
                if cell.isEmpty { out.append(nil) } else if let n = Self.number(cell, decimal: sign) { out.append(n) } else { return nil }
            }
            return out.contains { $0 != nil } ? out : nil
        }
        guard let found = read(sign) else { return nil }
        if let proven = found.compactMap({ $0?.decimal }).first, proven != sign { return read(proven) }
        return found
    }

    func isRight(_ column: Int, locale: Locale = .current) -> Bool {
        let d = dashes[column]
        if d.hasSuffix(":") { return !d.hasPrefix(":") }
        return !d.hasPrefix(":") && numbers(in: column, locale: locale) != nil
    }
    func isCentred(_ column: Int) -> Bool { dashes[column].hasPrefix(":") && dashes[column].hasSuffix(":") }

    /// The last line for one column. The first column has room only for the word "Total".
    func summaryText(_ column: Int, locale: Locale = .current) -> String? {
        guard column > 0, summary != .none, let all = numbers(in: column, locale: locale)?.compactMap({ $0 }), !all.isEmpty else { return nil }
        if summary == .count { return "\(all.count)" }
        let sum = all.reduce(Decimal(0)) { $0 + $1.value }, places = all.map(\.decimals).max() ?? 0
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.decimalSeparator = String(all.compactMap(\.decimal).first ?? locale.decimalSeparator?.first ?? ".")
        let group = all.compactMap(\.group).first
        f.usesGroupingSeparator = group != nil
        if let group { f.groupingSeparator = String(group) }
        f.minimumFractionDigits = places; f.maximumFractionDigits = summary == .average ? max(2, places) : places
        f.roundingMode = .halfUp
        let value = summary == .average ? sum / Decimal(all.count) : sum
        let text = f.string(from: abs(value) as NSDecimalNumber) ?? "\(abs(value))"
        // The unit is only repeated when every amount has the same one.
        let same = all.allSatisfy { $0.prefix.trimmingCharacters(in: .whitespaces) == all[0].prefix.trimmingCharacters(in: .whitespaces) && $0.suffix.trimmingCharacters(in: .whitespaces) == all[0].suffix.trimmingCharacters(in: .whitespaces) }
        return (value < 0 ? "-" : "") + (same ? all[0].prefix + text + all[0].suffix : text)
    }
    func hasSummary(locale: Locale = .current) -> Bool { (0..<columns).contains { summaryText($0, locale: locale) != nil } }

    // MARK: Spreadsheets

    static let type = NSPasteboard.PasteboardType("io.github.ardakyncu.desktoppad.table")

    /// Puts the table on the clipboard so that Numbers, Excel and Google Sheets get real cells.
    func copy(to board: NSPasteboard) {
        let plain = rows.map { $0.map(Markdown.unmarked) }
        let safe = { (t: String) in t.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") }
        let html = "<meta charset=\"utf-8\"><table>" + plain.enumerated().map { i, row in "<tr>" + row.map { i == 0 ? "<th>\(safe($0))</th>" : "<td>\(safe($0))</td>" }.joined() + "</tr>" }.joined() + "</table>"
        let tabs = plain.map { $0.map { $0.hasPrefix("\"") || $0.contains("\t") ? "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : $0 }.joined(separator: "\t") }.joined(separator: "\n")
        board.clearContents()
        var copy = self; copy.isSpaced = false
        board.setString(copy.source, forType: Self.type)
        board.setString(html, forType: .html)
        board.setString(tabs, forType: .tabularText)
        board.setString(tabs, forType: .string)
    }

    /// A table on the clipboard: our own, cells from a spreadsheet, or a Markdown table on its own.
    init?(_ board: NSPasteboard) {
        if let own = board.string(forType: Self.type).flatMap(Table.init(source:)) { self = own; return }
        guard let text = board.string(forType: .string).map(PadTextView.clean) else { return nil }
        self.init(pasted: text, isSheet: board.string(forType: .html)?.range(of: "<table", options: .caseInsensitive) != nil)
    }
    init?(pasted text: String, isSheet: Bool) {
        let trimmed = text.trimmingCharacters(in: .newlines), lines = trimmed.components(separatedBy: "\n")
        if Self.length(lines, at: 0) == lines.count, let table = Table(source: trimmed) { self = table; return }
        guard text.contains("\t") else { return nil }
        let cells = Self.tabbed(text), width = cells[0].count
        // Text that merely contains tabs, such as indented code, stays text.
        guard width > 1, cells.allSatisfy({ $0.count == width }), isSheet || (cells.count > 1 && !cells.allSatisfy { $0[0].isEmpty }) else { return nil }
        self.init(rows: cells)
    }
    /// Tab-separated cells. Spreadsheets put quotes around cells that contain line breaks.
    static func tabbed(_ text: String) -> [[String]] {
        var rows: [[String]] = [[""]], quoted = false, chars = Array(text)
        while chars.last == "\n" { chars.removeLast() }
        var i = 0
        func add(_ c: Character) { rows[rows.count - 1][rows[rows.count - 1].count - 1].append(c) }
        while i < chars.count {
            let c = chars[i]
            if quoted {
                if c == "\"" { if i + 1 < chars.count, chars[i + 1] == "\"" { add("\""); i += 1 } else { quoted = false } } else { add(c == "\n" ? " " : c) }
            } else if c == "\"", rows.last!.last!.isEmpty, chars[(i + 1)...].contains("\"") { quoted = true }
            else if c == "\t" { rows[rows.count - 1].append("") } else if c == "\n" { rows.append([""]) } else { add(c) }
            i += 1
        }
        return rows.map { $0.map { $0.trimmingCharacters(in: .whitespaces) } }
    }
}
