import XCTest
@testable import DesktopPad

final class TableTests: XCTestCase {
    let en = Locale(identifier: "en_US"), tr = Locale(identifier: "tr_TR")
    func value(_ t: String, _ sign: Character = ".") -> Double? { Table.number(t, decimal: sign).map { NSDecimalNumber(decimal: $0.value).doubleValue } }
    func sum(_ cells: [String], _ s: Table.Summary = .total, _ l: Locale? = nil) -> String? { var t = Table(rows: [["a", "b"]] + cells.map { ["x", $0] }); t.summary = s; return t.summaryText(1, locale: l ?? en) }

    func testNotesWithTablesKeepEveryCharacter() {
        let t = "| Item | Cost |\n| --- | ---: |\n| Train | 48 |"
        for body in [t, t + "\n", t + "\n\n", t + "\n\nafter", t + "\nafter", "before\n" + t, "before\n\n" + t + "\n\n\nafter", "|a|b|\n|-|:-:|\n|1|\n|1|2|3|", "a | b\n--- | ---\n1 | 2\nend", t + "\n<!-- total: average -->\n\nx", t + "\n\n" + t, "```\n" + t + "\n```", "| only | a line |", "yes | no\n---", "|  |  |\n| --- | --- |\n|  |  |"] {
            XCTAssertEqual(Markdown.join(Markdown.split(body)), body)
        }
        XCTAssertEqual(Markdown.split("a\n" + t + "\n\nb"), [.text("a"), .table(t + "\n"), .text("b")])
        XCTAssertEqual(Markdown.split("| only | a line |"), [.text("| only | a line |")]); XCTAssertEqual(Markdown.split("yes | no\n---"), [.text("yes | no\n---")])
        XCTAssertEqual(Markdown.split("```\n" + t + "\n```"), [.code(language: "", t)])
        XCTAssertEqual(Markdown.spaced([.table(t), .text("")]), [.table(t + "\n"), .text("")]); XCTAssertEqual(Markdown.split(t + "\n\n"), [.table(t + "\n"), .text("")])
    }
    func testReadingAndWriting() {
        let t = Table(source: "| A \\| B | **C** |\n|:--|--:|\n| 1 | 2 | 3 |\n| back\\\\\\| | |")!
        XCTAssertEqual(t.rows, [["A | B", "**C**", ""], ["1", "2", "3"], ["back\\\\|", "", ""]]) // An extra cell widens the table, so nothing is lost.
        XCTAssertEqual(Table(source: t.source), t); XCTAssertFalse(t.isRight(0)); XCTAssertTrue(t.isRight(1))
        for cell in ["|", "\\", "\\|", "a\\", "||", "- [ ] x", "", "```", "<b>"] { var u = Table.empty(); u.set(1, 0, cell); XCTAssertEqual(Table(source: u.source)?.rows[1][0], cell) }
        var s = Table(rows: [["a", "b"], ["x", "1"]]); s.summary = .none; s.isSpaced = true
        XCTAssertEqual(Table(source: s.source), s); XCTAssertEqual(Markdown.split(s.source + "\nend"), [.table(s.source), .text("end")])
        var line = Table.empty(); line.set(0, 0, "two\nlines"); XCTAssertEqual(Table(source: line.source)?.rows[0][0], "two lines")
    }
    func testNumbers() {
        for (t, v) in [("48", 48), ("-5", -5), ("−5", -5), ("(5)", -5), ("1,234.50", 1234.5), ("1.234,50", 1234.5), ("12,5", 12.5), ("€48", 48), ("-€48", -48), ("48 €", 48), ("1 250 TL", 1250), ("₺12,50", 12.5), ("1,234,567", 1234567), ("12%", 12), (".5", 0.5), ("0.125", 0.125), ("5.", 5), ("**7**", 7)] as [(String, Double)] { XCTAssertEqual(value(t), v, t) }
        for t in ["", "x", "12:30", "22.12.2026", "192.168.1.1", "0532 123 45 67", "0532", "3 kg", "1,23,4", "12 34", "(5", "a5", "1-2", "TL"] { XCTAssertNil(value(t), t) }
        XCTAssertEqual(value("1.234", "."), 1.234); XCTAssertEqual(value("1.234", ","), 1234); XCTAssertEqual(value("1,234", "."), 1234)
    }
    func testTotals() {
        XCTAssertEqual(sum(["48", "132", "56"]), "236"); XCTAssertEqual(sum(["48", "", "57"], .average), "52.5"); XCTAssertEqual(sum(["48", "", "57"], .count), "2"); XCTAssertNil(sum(["48"], Table.Summary.none))
        XCTAssertEqual(sum(["0.1", "0.2"]), "0.3"); XCTAssertEqual(sum(["€1,200.50", "€3"]), "€1,203.50"); XCTAssertEqual(sum(["12,50 TL", "7,5 TL"]), "20,00 TL"); XCTAssertEqual(sum(["$5", "€5"]), "10")
        XCTAssertEqual(sum(["1.250", "12,50"]), "1.262,50") // 12,50 settles what the point in 1.250 means.
        XCTAssertEqual(sum(["1.250", "2.000"], .total, tr), "3.250"); XCTAssertEqual(sum(["-€5", "€2"]), "-€3"); XCTAssertEqual(sum(["10", "-"]), "10")
        XCTAssertNil(sum(["48", "about 3"])); XCTAssertNil(sum(["", ""])); XCTAssertNil(Table(rows: [["a"], ["1"]]).summaryText(0, locale: en))
        XCTAssertEqual(Note(id: "1", body: "Costs\n| a | b |\n| --- | --- |\n| x | 4 |\n| y | 5 |", created: Date(), edited: Date(), position: 1).tableTotal, "9")
    }
    func testSortAndShape() {
        var t = Table(rows: [["n", "v"], ["b", "10"], ["a", "9"], ["d", ""], ["ç", "100"], ["c", "9"]])
        t.sort(by: 1, locale: en); XCTAssertEqual(t.rows.map { $0[0] }, ["n", "a", "c", "b", "ç", "d"]); t.sort(by: 1, locale: en); XCTAssertEqual(t.rows.map { $0[0] }, ["n", "ç", "b", "a", "c", "d"])
        t.sort(by: 0, locale: tr); XCTAssertEqual(t.rows.map { $0[0] }, ["n", "a", "b", "c", "ç", "d"])
        t.addColumn(at: 1); t.addRow(at: 1); XCTAssertEqual(t.columns, 3); XCTAssertEqual(t.rows[1], ["", "", ""]); t.removeColumn(1); t.removeRow(1); XCTAssertEqual(t.rows.count, 6); XCTAssertEqual(Table(source: t.source), t)
        var p = Table.empty(); p.paste([["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]], row: 1, column: 1); XCTAssertEqual(p.rows[3], ["", "7", "8", "9"]); XCTAssertEqual(Table(source: p.source), p)
    }
    func testSpreadsheets() {
        XCTAssertEqual(Table(pasted: "Item\tCost\nTrain\t48\n", isSheet: false)?.rows, [["Item", "Cost"], ["Train", "48"]])
        XCTAssertEqual(Table(pasted: "\"two\nlines\"\t\"say \"\"hi\"\"\"\nx\t5\"", isSheet: true)?.rows, [["two lines", "say \"hi\""], ["x", "5\""]])
        XCTAssertEqual(Table(pasted: "a\tb", isSheet: true)?.rows, [["a", "b"]])
        for text in ["a\tb", "\tif x\n\t\ty", "\tone\n\ttwo", "plain\ntext", "no tabs", "a\tb\nc"] { XCTAssertNil(Table(pasted: text, isSheet: false), text) }
        let board = NSPasteboard(name: .init("local.desktoppad.unit")); defer { board.releaseGlobally() }
        var t = Table(rows: [["**Item**", "Cost | €"], ["a < b", "\"q\""]]); t.summary = .count
        t.copy(to: board)
        XCTAssertEqual(Table(board), t); XCTAssertEqual(board.string(forType: .string), "Item\tCost | €\na < b\t\"\"\"q\"\"\"")
        XCTAssertTrue(board.string(forType: .html)!.contains("<tr><th>Item</th><th>Cost | €</th></tr><tr><td>a &lt; b</td>"))
        XCTAssertEqual(Table(pasted: board.string(forType: .string)!, isSheet: true)?.rows, [["Item", "Cost | €"], ["a < b", "\"q\""]])
    }
}
