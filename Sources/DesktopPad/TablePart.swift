import AppKit

/// A table in a note. The cells are drawn, and one text view moves to the cell being edited.
final class TablePart: NSView, PartView {
    struct Cell: Equatable { var row: Int, column: Int }

    let view: PadTextView
    private(set) var table: Table
    private(set) var segment: Segment
    /// The cell with the cursor.
    private(set) var cell: Cell?
    var terms: [String] = [] { didSet { if terms != oldValue { cache = [:]; onResize?() } } }
    /// Before a change, for undo; after it, for saving; and when only the size may differ.
    var willChange: (() -> Void)?, didChange: (() -> Void)?, onResize: (() -> Void)?
    var onCopy: ((Table) -> Void)?, onDelete: (() -> Void)?

    private let scroll = SidewaysScrollView(), grid = TableGrid(), tools = TableTools()
    private var hovering = false { didSet { refreshTools() } }

    init?(_ source: String, owner: PadTextOwner) {
        guard let table = Table(source: source) else { return nil }
        self.table = table; segment = .table(source)
        view = PadTextView.make(.cell, owner: owner)
        super.init(frame: .zero)
        view.isHidden = true
        view.onStep = { [weak self] in self?.step($0) ?? false }
        view.onPasteTable = { [weak self] in self?.paste($0) }
        grid.part = self
        grid.addSubview(view)
        scroll.drawsBackground = false; scroll.hasHorizontalScroller = true; scroll.autohidesScrollers = true; scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = .none
        scroll.documentView = grid
        addSubview(scroll); addSubview(tools)
        tools.part = self
        refreshTools()
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    var text: PadTextView? { view }
    override var isFlipped: Bool { true }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    #if DEBUG
    var gridWidth: CGFloat { grid.frame.width }
    var shownTotals: [String] { (0..<table.columns).map { total($0)?.string ?? "" } }
    func frame(of cell: Cell) -> NSRect { convert(rect(cell), from: grid) }
    #endif

    // MARK: Changes

    private func save() {
        segment = .table(table.source)
        layoutCells()
        didChange?()
        refreshTools()
    }
    private func change(_ edit: (inout Table) -> Void) {
        willChange?()
        edit(&table)
        // The active cell may have been in the row or column that is gone.
        cell = cell.map { Cell(row: min($0.row, table.rows.count - 1), column: min($0.column, table.columns - 1)) }
        save()
    }
    /// The text of the active cell changed.
    func edited() {
        guard let cell else { return }
        table.set(cell.row, cell.column, view.string)
        segment = .table(table.source)
        styleEditor()
        refreshTools()
    }

    private var place: Cell { cell ?? Cell(row: table.rows.count - 1, column: table.columns - 1) }
    func addRow() { let p = place; change { $0.addRow(at: p.row + 1) }; open(Cell(row: p.row + 1, column: cell == nil ? 0 : p.column)) }
    func addColumn() { let p = place; change { $0.addColumn(at: p.column + 1) }; open(Cell(row: cell == nil ? 0 : p.row, column: p.column + 1)) }
    func deleteRow() {
        guard let p = cell else { return }
        if table.rows.count == 1 { onDelete?(); return }
        change { $0.removeRow(p.row) }
        open(Cell(row: min(p.row, table.rows.count - 1), column: p.column))
    }
    func deleteColumn() {
        guard let p = cell else { return }
        if table.columns == 1 { onDelete?(); return }
        change { $0.removeColumn(p.column) }
        open(Cell(row: p.row, column: min(p.column, table.columns - 1)))
    }
    func sort() {
        guard let p = cell else { return }
        change { $0.sort(by: p.column) }
        open(p)
    }
    /// The icons under the table, for the keyboard.
    var commands: [Command] {
        [Command(title: "Add Row") { [weak self] in self?.addRow() }, Command(title: "Add Column") { [weak self] in self?.addColumn() },
         Command(title: "Delete Row") { [weak self] in self?.deleteRow() }, Command(title: "Delete Column") { [weak self] in self?.deleteColumn() },
         Command(title: "Sort by This Column") { [weak self] in self?.sort() }]
        + Table.Summary.allCases.map { kind in Command(title: kind.name, isOn: table.summary == kind) { [weak self] in self?.setSummary(kind) } }
        + [Command(title: "Copy Table") { [weak self] in self.map { $0.onCopy?($0.table) } }, Command(title: "Delete Table") { [weak self] in self?.onDelete?() }]
    }
    func setSummary(_ new: Table.Summary) { if new != table.summary { change { $0.summary = new } } }
    private func paste(_ new: Table) {
        guard let p = cell else { return }
        change { $0.paste(new.rows, row: p.row, column: p.column) }
        open(Cell(row: p.row + new.rows.count - 1, column: p.column + new.columns - 1))
    }
    func showSummaryMenu(from view: NSView, at point: NSPoint) {
        let menu = NSMenu()
        for kind in Table.Summary.allCases {
            let item = NSMenuItem(title: kind.name, action: #selector(pickSummary(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = kind.rawValue; item.state = kind == table.summary ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: point, in: view)
    }
    @objc private func pickSummary(_ item: NSMenuItem) { if let kind = (item.representedObject as? String).flatMap(Table.Summary.init) { setSummary(kind) } }

    // MARK: The cursor

    enum Caret { case start, end, all, keep }

    /// Moves the cursor to a cell.
    func open(_ new: Cell, _ caret: Caret = .end) {
        let to = Cell(row: min(max(0, new.row), table.rows.count - 1), column: min(max(0, new.column), table.columns - 1))
        cell = to
        view.string = table.rows[to.row][to.column]
        let name = Markdown.unmarked(table.rows[0][to.column])
        view.setAccessibilityLabel(to.row == 0 ? "Column name \(to.column + 1)" : "\(name.isEmpty ? "Column \(to.column + 1)" : name), row \(to.row)")
        view.isHidden = false
        view.setAccessibilityParent(grid.element(to.row, to.column))
        styleEditor()
        layoutCells()
        switch caret {
        case .start: view.setSelectedRange(NSRange(location: 0, length: 0))
        case .end: view.setSelectedRange(NSRange(location: view.ns.length, length: 0))
        case .all: view.setSelectedRange(NSRange(location: 0, length: view.ns.length))
        case .keep: break
        }
        if window?.firstResponder !== view { window?.makeFirstResponder(view) }
        onResize?()
        let area = rect(to).insetBy(dx: -4, dy: -4)
        grid.scrollToVisible(area)
        scrollToVisible(convert(area, from: grid))
        refreshTools()
    }
    /// The keyboard focus moved somewhere in the window.
    func focusChanged() {
        guard cell != nil, window?.firstResponder !== view else { return }
        cell = nil
        view.isHidden = true
        layoutCells()
        onResize?()
        refreshTools()
    }

    /// Keys that move between cells. False means the cursor leaves the table.
    private func step(_ key: PadTextView.Step) -> Bool {
        guard let c = cell else { return false }
        let last = Cell(row: table.rows.count - 1, column: table.columns - 1)
        switch key {
        case .up:
            if c.row == 0 { return false }
            open(Cell(row: c.row - 1, column: c.column))
        case .down:
            if c.row == last.row { return false }
            open(Cell(row: c.row + 1, column: c.column))
        case .enter:
            if spread(c) { return true }
            if c.row < last.row { open(Cell(row: c.row + 1, column: c.column)) }
            else if c.row > 1, Table.isBlank(table.rows[c.row]) {
                // Return on an empty last row ends the table, as it does for lists.
                change { $0.removeRow(c.row) }
                cell = Cell(row: c.row - 1, column: c.column)
                return false
            } else { change { $0.addRow(at: c.row + 1) }; open(Cell(row: c.row + 1, column: 0)) }
        case .tab:
            if c.column < last.column { open(Cell(row: c.row, column: c.column + 1), .all) }
            else if c.row < last.row { open(Cell(row: c.row + 1, column: 0), .all) }
            else { change { $0.addRow(at: c.row + 1) }; open(Cell(row: c.row + 1, column: 0)) }
        case .backTab, .left:
            let caret = key == .left ? Caret.end : .all
            if c.column > 0 { open(Cell(row: c.row, column: c.column - 1), caret) }
            else if c.row > 0 { open(Cell(row: c.row - 1, column: last.column), caret) }
            else { return key == .backTab }
        case .right:
            if c.column < last.column { open(Cell(row: c.row, column: c.column + 1), .start) }
            else if c.row < last.row { open(Cell(row: c.row + 1, column: 0), .start) } else { return false }
        case .emptyBackspace:
            if table.isBlank { return false }
            if c.row > 0, table.rows.count > 2, Table.isBlank(table.rows[c.row]) {
                change { $0.removeRow(c.row) }
                open(Cell(row: c.row - 1, column: last.column))
            } else { _ = step(.left) }
        case .leave: return false
        }
        return true
    }

    /// A row typed as Markdown, "| a | b |", goes into the cells. The dashes under the names are not needed.
    private func spread(_ c: Cell) -> Bool {
        let typed = table.rows[c.row][c.column]
        guard c.row > 0, c.column == 0, typed.hasPrefix("|"), typed.count > 2, Table.isBlank(Array(table.rows[c.row].dropFirst())), let cells = Table.cells(typed), cells.count > 1 || typed.hasSuffix("|") else { return false }
        let isDashes = cells.allSatisfy(Table.isDashes)
        change {
            $0.paste([isDashes ? [""] : cells], row: c.row, column: 0)
            if !isDashes, c.row == $0.rows.count - 1 { $0.addRow(at: c.row + 1) }
        }
        open(Cell(row: isDashes ? c.row : c.row + 1, column: 0))
        return true
    }

    // MARK: Sizes

    static let padding: CGFloat = 7, toolRoom: CGFloat = 22
    static var line: CGFloat { Look.line }
    static var rowHeight: CGFloat { Look.line + 9 }
    private struct Key: Hashable { var text: String, isHeader: Bool, align: Int, isActive: Bool }
    private var cache: [Key: (text: NSAttributedString, width: CGFloat)] = [:]
    fileprivate var widths: [CGFloat] = [], tops: [CGFloat] = [0], width: CGFloat = 0
    fileprivate var aligns: [NSTextAlignment] = [], totals: [String?] = []
    fileprivate var hasSummary: Bool { totals.contains { $0 != nil } }

    private func styled(_ text: String, header: Bool, column: Int, active: Bool = false) -> (text: NSAttributedString, width: CGFloat) {
        let align = aligns[column], key = Key(text: text, isHeader: header, align: align.rawValue, isActive: active)
        if let hit = cache[key] { return hit }
        let s = NSMutableAttributedString(string: text)
        TextStyler.styleCell(s, header: header, align: align, active: active, terms: terms)
        let size = text.isEmpty ? 0 : s.boundingRect(with: NSSize(width: 10_000, height: 10_000), options: [.usesLineFragmentOrigin]).width.rounded(.up) + 1
        if cache.count > 5_000 { cache = [:] }
        cache[key] = (s, size)
        return (s, size)
    }
    fileprivate func drawn(_ row: Int, _ column: Int) -> NSAttributedString { styled(table.rows[row][column], header: row == 0, column: column).text }
    fileprivate func total(_ column: Int) -> NSAttributedString? {
        if column == 0 { return hasSummary ? styled(table.summary.name, header: true, column: 0).text : nil }
        return totals[column].map { styled($0, header: true, column: column).text }
    }

    private func layoutCells() {
        guard width > 0 else { return }
        let columns = 0..<table.columns, isNumber = columns.map { table.isRight($0) }
        aligns = columns.map { isNumber[$0] ? .right : table.isCentred($0) ? .center : .left }
        totals = columns.map { table.summaryText($0) }
        let pad = 2 * Self.padding
        // As wide as the longest cell, up to a limit where the text wraps instead.
        var natural = columns.map { _ in CGFloat(48) }
        for (r, row) in table.rows.enumerated() { for c in columns { natural[c] = max(natural[c], styled(row[c], header: r == 0, column: c, active: cell == Cell(row: r, column: c)).width + pad) } }
        for c in columns { if let t = c == 0 && hasSummary ? table.summary.name : totals[c] { natural[c] = max(natural[c], styled(t, header: true, column: c).width + pad) } }
        natural = natural.map { min($0, 260) }
        let sum = natural.reduce(0, +)
        if sum <= width {
            let stretchy = columns.filter { !isNumber[$0] }, share = stretchy.isEmpty ? Array(columns) : stretchy
            for c in share { natural[c] += (width - sum) / CGFloat(share.count) }
        } else {
            let slack = columns.map { isNumber[$0] ? 0 : max(0, natural[$0] - 110) }, room = slack.reduce(0, +)
            if room > 0 { let cut = min(1, (sum - width) / room); for c in columns { natural[c] -= slack[c] * cut } }
        }
        widths = natural.map { $0.rounded(.down) }
        let used = widths.reduce(0, +)
        if used < width, width - used < CGFloat(table.columns) { widths[table.columns - 1] += width - used }
        tops = [0]
        for (r, row) in table.rows.enumerated() {
            var h = Self.rowHeight
            for c in columns {
                let item = styled(row[c], header: r == 0, column: c, active: cell == Cell(row: r, column: c))
                if item.width > widths[c] - pad { h = max(h, height(item.text, widths[c] - pad) + 9) }
            }
            tops.append(tops[r] + h)
        }
        let all = max(width, widths.reduce(0, +)), bottom = tops.last! + (hasSummary ? Self.rowHeight : 0)
        grid.frame = NSRect(x: 0, y: 0, width: all, height: bottom)
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: bottom)
        if let cell {
            let r = content(cell).offsetBy(dx: 0, dy: -Look.nudge(Look.face(Look.size, cell.row == 0 ? .semibold : .regular)))
            view.frame = r
            view.textContainer?.size = NSSize(width: r.width, height: .greatestFiniteMagnitude)
        }
        grid.setAccessibilityLabel("Table, \(table.rows.count - 1) rows, \(table.columns) columns")
        grid.needsDisplay = true
    }
    private func height(_ text: NSAttributedString, _ width: CGFloat) -> CGFloat {
        (text.boundingRect(with: NSSize(width: max(10, width), height: 100_000), options: [.usesLineFragmentOrigin]).height / Self.line).rounded(.up) * Self.line
    }
    fileprivate func rect(_ c: Cell) -> NSRect { NSRect(x: widths[..<c.column].reduce(0, +), y: tops[c.row], width: widths[c.column], height: tops[c.row + 1] - tops[c.row]) }
    fileprivate func content(_ c: Cell) -> NSRect { let r = rect(c); return NSRect(x: r.minX + Self.padding, y: r.minY + 4, width: r.width - 2 * Self.padding, height: r.height - 9) }

    func height(for width: CGFloat) -> CGFloat {
        self.width = width
        layoutCells()
        let size = tools.fit()
        tools.frame = NSRect(x: max(0, width - size.width), y: grid.frame.height - 3, width: size.width, height: size.height)
        return grid.frame.height + Self.toolRoom
    }

    func restyle() { cache = [:]; styleEditor() }
    private func styleEditor() {
        guard let cell, let storage = view.textStorage, !view.hasMarkedText() else { return }
        let align: NSTextAlignment = table.isRight(cell.column) ? .right : table.isCentred(cell.column) ? .center : .left
        TextStyler.styleCell(storage, header: cell.row == 0, align: align, active: true, terms: terms)
        view.typingAttributes = TextStyler.cellBase(header: cell.row == 0, align: align)
    }
    private func refreshTools() {
        tools.isHidden = cell == nil && !hovering
        tools.isActive = cell != nil
        let size = tools.fit()
        tools.frame = NSRect(x: max(0, width - size.width), y: tools.frame.minY, width: size.width, height: size.height)
    }
}

/// Draws the cells and turns clicks into a cursor.
final class TableGrid: NSView {
    fileprivate weak var part: TablePart?
    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true); setAccessibilityRole(.table)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }

    // MARK: VoiceOver

    private var lines: [TableRowElement] = []
    /// One element for each row, the totals included. They stay the same while you type.
    private var allLines: [TableRowElement] {
        guard let part, !part.widths.isEmpty else { return [] }
        let count = part.table.rows.count + (part.hasSummary ? 1 : 0)
        if lines.count != count || lines.first?.cells.count != part.table.columns { lines = (0..<count).map { TableRowElement(grid: self, row: $0, columns: part.table.columns) } }
        return lines
    }
    func element(_ row: Int, _ column: Int) -> NSAccessibilityElement? {
        let all = allLines
        return all.indices.contains(row) && all[row].cells.indices.contains(column) ? all[row].cells[column] : nil
    }
    override func accessibilityChildren() -> [Any]? { allLines }
    override func accessibilityRows() -> [Any]? { allLines }
    override func accessibilityVisibleRows() -> [Any]? { allLines }
    override func accessibilityRowCount() -> Int { allLines.count }
    override func accessibilityColumnCount() -> Int { part?.table.columns ?? 0 }
    override func accessibilityCell(forColumn column: Int, row: Int) -> Any? { element(row, column) }

    fileprivate func area(_ row: Int, _ column: Int?) -> NSRect {
        guard let part, row < part.tops.count, column ?? 0 < part.widths.count else { return .zero }
        let isTotal = row == part.table.rows.count
        guard let column else { return NSRect(x: 0, y: part.tops[row], width: bounds.width, height: isTotal ? TablePart.rowHeight : part.tops[row + 1] - part.tops[row]) }
        return isTotal ? totalRect(column) : part.rect(.init(row: row, column: column))
    }
    fileprivate func words(_ row: Int, _ column: Int) -> (name: String, text: String) {
        guard let part, column < part.table.columns else { return ("", "") }
        let head = Markdown.unmarked(part.table.rows[0][column]), name = head.isEmpty ? "Column \(column + 1)" : head
        if row == part.table.rows.count { return (name, part.total(column)?.string ?? "") }
        guard row < part.table.rows.count else { return ("", "") }
        return row == 0 ? ("Column name \(column + 1)", head) : (name, Markdown.unmarked(part.table.rows[row][column]))
    }
    fileprivate func editor(_ row: Int, _ column: Int) -> PadTextView? { part?.cell == .init(row: row, column: column) ? part?.view : nil }
    fileprivate func edit(_ row: Int, _ column: Int) -> Bool {
        guard let part, row < part.table.rows.count else { return false }
        part.open(.init(row: row, column: column)); return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let part, !part.widths.isEmpty else { return }
        let table = part.table, count = table.rows.count
        for r in 0..<count where part.tops[r + 1] >= dirtyRect.minY && part.tops[r] <= dirtyRect.maxY {
            for c in 0..<table.columns {
                let cell = TablePart.Cell(row: r, column: c)
                if part.cell == cell {
                    Look.box.setFill()
                    NSBezierPath(roundedRect: part.rect(cell).insetBy(dx: 1, dy: 1).offsetBy(dx: 0, dy: -0.5), xRadius: 5, yRadius: 5).fill()
                }
                if !table.rows[r][c].isEmpty {
                    if part.cell != cell { part.drawn(r, c).draw(with: part.content(cell), options: [.usesLineFragmentOrigin]) }
                } else if r == 0, part.cell != nil {
                    let hint = NSMutableAttributedString(string: "Name", attributes: TextStyler.cellBase(header: true, align: part.aligns[c]))
                    hint.addAttribute(.foregroundColor, value: Look.soft(0.45), range: NSRange(location: 0, length: 4))
                    hint.draw(with: part.content(cell), options: [.usesLineFragmentOrigin])
                }
            }
            if r < count - 1 || part.hasSummary {
                Look.ink(r == 0 || r == count - 1 ? 0.3 : 0.14).setFill()
                NSRect(x: TablePart.padding, y: part.tops[r + 1] - 1, width: bounds.width - 2 * TablePart.padding, height: 1).fill()
            }
        }
        guard part.hasSummary else { return }
        for c in 0..<table.columns { part.total(c)?.draw(with: totalRect(c).insetBy(dx: TablePart.padding, dy: 4), options: [.usesLineFragmentOrigin]) }
    }
    private func totalRect(_ column: Int) -> NSRect {
        guard let part else { return .zero }
        return NSRect(x: part.widths[..<column].reduce(0, +), y: part.tops.last!, width: part.widths[column], height: TablePart.rowHeight)
    }

    func cell(at point: NSPoint) -> TablePart.Cell? {
        guard let part, point.y < part.tops.last! else { return nil }
        let r = part.tops.dropFirst().firstIndex { point.y < $0 }.map { $0 - 1 } ?? 0
        var x: CGFloat = 0
        for (c, w) in part.widths.enumerated() { x += w; if point.x < x { return .init(row: r, column: c) } }
        return .init(row: r, column: part.widths.count - 1)
    }

    override func mouseDown(with event: NSEvent) {
        guard let part else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard let cell = cell(at: point) else {
            if part.hasSummary { part.showSummaryMenu(from: self, at: NSPoint(x: TablePart.padding, y: part.tops.last! + 4)) }
            return
        }
        if part.cell != cell, let url = link(at: point, in: cell) { NSWorkspace.shared.open(url); return }
        part.open(cell, .end)
        // The click itself then places the cursor inside the text.
        if part.view.frame.contains(point), !part.view.string.isEmpty { part.view.mouseDown(with: event) }
    }
    private func link(at point: NSPoint, in cell: TablePart.Cell) -> URL? {
        guard let part, part.table.rows[cell.row][cell.column].contains(":") else { return nil }
        let area = part.content(cell), storage = NSTextStorage(attributedString: part.drawn(cell.row, cell.column))
        let layout = NSLayoutManager(), box = NSTextContainer(size: NSSize(width: area.width, height: 100_000))
        box.lineFragmentPadding = 0
        layout.addTextContainer(box); storage.addLayoutManager(layout)
        let at = NSPoint(x: point.x - area.minX, y: point.y - area.minY), glyph = layout.glyphIndex(for: at, in: box)
        guard storage.length > 0, layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: box).contains(at) else { return nil }
        return storage.attribute(TextStyler.cellLink, at: layout.characterIndexForGlyph(at: glyph), effectiveRange: nil) as? URL
    }
}

/// The icons under a table. Without a cursor in the table only the first ones make sense.
final class TableTools: NSView {
    fileprivate weak var part: TablePart?
    private var always: [IconButton] = [], active: [IconButton] = []
    var isActive = false

    init() {
        super.init(frame: .zero)
        isHidden = true
        always = [IconButton("Add row", .addRow) { [weak self] in self?.part?.addRow() }, IconButton("Add column", .addColumn) { [weak self] in self?.part?.addColumn() },
                  IconButton("Copy table", .copy) { [weak self] in self?.part.map { $0.onCopy?($0.table) } }]
        var total: IconButton!
        total = IconButton("Total, average or count", .sum) { [weak self] in self?.part?.showSummaryMenu(from: total, at: NSPoint(x: 0, y: total.bounds.maxY + 4)) }
        active = [IconButton("Delete row", .deleteRow) { [weak self] in self?.part?.deleteRow() }, IconButton("Delete column", .deleteColumn) { [weak self] in self?.part?.deleteColumn() },
                  IconButton("Sort by this column", .sort) { [weak self] in self?.part?.sort() }, total,
                  IconButton("Delete table", .delete) { [weak self] in self?.part?.onDelete?() }]
        (active + always).forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    /// The icons that are always there keep their place on the right when the others appear.
    func fit() -> NSSize {
        active.forEach { $0.isHidden = !isActive }
        let shown = (isActive ? active : []) + always
        for (i, b) in shown.enumerated() { b.frame.origin = NSPoint(x: CGFloat(i) * 26, y: 0); b.setFrameSize(NSSize(width: 26, height: 24)) }
        needsDisplay = true
        return NSSize(width: CGFloat(shown.count) * 26, height: 24)
    }
    override func draw(_ dirtyRect: NSRect) {
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        Look.solid(behind: self).setFill(); p.fill()
        Look.ink(0.18).setStroke(); p.stroke()
    }
}

/// One row of a table, as VoiceOver sees it. The cells are drawn, so they have no views.
final class TableRowElement: NSAccessibilityElement {
    fileprivate weak var grid: TableGrid?
    private let row: Int
    private(set) var cells: [TableCellElement] = []
    init(grid: TableGrid, row: Int, columns: Int) {
        self.grid = grid; self.row = row
        super.init()
        cells = (0..<columns).map { TableCellElement(line: self, row: row, column: $0) }
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .row }
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { .tableRow }
    override func accessibilityIndex() -> Int { row }
    override func accessibilityParent() -> Any? { grid }
    override func accessibilityChildren() -> [Any]? { cells }
    override func accessibilityFrame() -> NSRect { grid.map { $0.onScreen($0.area(row, nil)) } ?? .zero }
}
final class TableCellElement: NSAccessibilityElement {
    private weak var line: TableRowElement?
    private let row: Int, column: Int
    fileprivate init(line: TableRowElement, row: Int, column: Int) { self.line = line; self.row = row; self.column = column; super.init() }
    private var grid: TableGrid? { line?.grid }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .cell }
    override func accessibilityParent() -> Any? { line }
    override func accessibilityLabel() -> String? { grid?.words(row, column).name }
    override func accessibilityValue() -> Any? { grid.map { let t = $0.words(row, column).text; return t.isEmpty ? "empty" : t } }
    override func accessibilityRowIndexRange() -> NSRange { NSRange(location: row, length: 1) }
    override func accessibilityColumnIndexRange() -> NSRange { NSRange(location: column, length: 1) }
    override func accessibilityChildren() -> [Any]? { grid?.editor(row, column).map { [$0] } ?? [] }
    override func accessibilityFrame() -> NSRect { grid.map { $0.onScreen($0.area(row, column)) } ?? .zero }
    /// Puts the cursor in the cell.
    override func accessibilityPerformPress() -> Bool { grid?.edit(row, column) ?? false }
}
extension NSView {
    func onScreen(_ r: NSRect) -> NSRect { window?.convertToScreen(convert(r, to: nil)) ?? .zero }
}
