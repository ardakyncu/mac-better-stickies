import SQLite3
import XCTest
@testable import DesktopPad

final class ThemeTests: XCTestCase {
    override func tearDown() { Look.use(.plain, coloursNotes: false) }

    /// Mixes a see-through colour, as drawn on light or dark paper, onto a ground.
    func seen(_ colour: NSColor, on ground: RGB, dark: Bool) -> RGB {
        var c = NSColor.clear
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance { c = colour.usingColorSpace(.sRGB)! }
        return ground.mixed(RGB(c)!, c.alphaComponent)
    }
    func check(_ theme: Theme, colours: Bool, _ name: String) {
        Look.use(theme, coloursNotes: colours)
        for dark in [false, true] {
            for paper in Look.papers(dark: dark) {
                for ground in [paper, seen(Look.box, on: paper, dark: dark)] {
                    XCTAssertGreaterThanOrEqual(seen(Look.text, on: ground, dark: dark).contrast(ground), 4.5, "\(name) text on \(ground.hex)")
                    for (what, c) in [("quiet", Look.quiet), ("done", Look.soft(0.66)), ("placeholder", Look.soft(0.6)), ("name", Look.soft(0.45))] { XCTAssertGreaterThanOrEqual(seen(c, on: ground, dark: dark).contrast(ground), 4.45, "\(name) \(what) on \(ground.hex)") }
                    let found = seen(Look.match, on: ground, dark: dark)
                    XCTAssertGreaterThanOrEqual(seen(Look.text, on: found, dark: dark).contrast(found), 4.5, "\(name) search match on \(ground.hex)")
                }
            }
        }
    }
    func testEveryThemeIsReadable() {
        for theme in Theme.all { for style in Theme.Style.allCases { for colours in [false, true] { var t = theme; t.style = style; check(t, colours: colours, "\(theme.name) \(style)") } } }
    }
    func testTextIsReadableOnAnyPaper() {
        var worst = 21.0
        for r in stride(from: 0, through: 1, by: 0.1) { for g in stride(from: 0, through: 1, by: 0.1) { for b in stride(from: 0, through: 1, by: 0.1) {
            var t = Theme.plain; t.paper = RGB(r, g, b).hex; t.style = .cards
            Look.use(t, coloursNotes: false)
            let paper = RGB(t.paper!)!, ink = Look.inkRGB(dark: paper.isDark), card = paper.mixed(Look.boxRGB(dark: paper.isDark), Look.boxPart)
            worst = min(worst, ink.contrast(paper), ink.contrast(card)); XCTAssertGreaterThanOrEqual(ink.contrast(paper), 4.5, t.paper!); XCTAssertGreaterThanOrEqual(ink.contrast(card), 4.5, t.paper!)
        } } }
        print("lowest contrast on any paper:", worst)
    }
    func testClearPaperStaysReadableOverAnyWallpaper() {
        for theme in Theme.all {
            var t = theme; t.clear = 1
            Look.use(t, coloursNotes: false)
            for dark in theme.paper == nil ? [false, true] : [RGB(theme.paper!)!.isDark] {
                for wall in [0.0, 0.5, 1] { let g = Look.paperRGB(dark: dark).mixed(RGB(white: wall), Look.transparency); XCTAssertGreaterThanOrEqual(Look.inkRGB(dark: dark).contrast(g), 4.5, theme.name) }
            }
            print(theme.name, "can be", Int((Look.transparency * 100).rounded()), "% clear")
        }
    }
    func testFonts() {
        for name in ["system", "serif", "rounded", "mono", "Georgia", "Not A Font"] {
            var t = Theme.plain; t.font = name; Look.use(t, coloursNotes: false)
            let s = NSTextStorage(string: "**bold** and *slanted*"); _ = TextStyler.style(s, active: nil, terms: [])
            XCTAssertEqual(Look.font.pointSize, 15); XCTAssertNotEqual(Look.face(15, .semibold).fontName, Look.font.fontName, name)
            let bold = s.attribute(.font, at: 3, effectiveRange: nil) as! NSFont, slanted = s.attribute(.font, at: 15, effectiveRange: nil) as! NSFont
            XCTAssertTrue(bold.fontName != Look.font.fontName || s.attribute(.strokeWidth, at: 3, effectiveRange: nil) != nil, name)
            XCTAssertTrue(slanted.fontDescriptor.symbolicTraits.contains(.italic) || CTFontGetMatrix(slanted).c != 0, name)
        }
        XCTAssertEqual(try JSONDecoder().decode(Theme.self, from: JSONEncoder().encode(Theme.all[2])), Theme.all[2])
        XCTAssertNil(RGB("blue")); XCTAssertEqual(RGB("#1c49ad")!.hex, "#1c49ad")
    }
    func testNotesFromTheVersionBeforeColoursStay() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pad-unit-\(UUID().uuidString)"); defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var db: OpaquePointer?; sqlite3_open(folder.appendingPathComponent("notes.db").path, &db)
        let old = "CREATE TABLE notes (id TEXT PRIMARY KEY, body TEXT NOT NULL, created REAL NOT NULL, edited REAL NOT NULL, pinned INTEGER NOT NULL, position REAL NOT NULL, archived REAL, archived_by_pad INTEGER NOT NULL, deleted REAL, window TEXT); INSERT INTO notes VALUES ('a','çay | süt',1,2,1,3,NULL,0,NULL,NULL),('b','old',1,2,0,1,5,1,NULL,NULL); PRAGMA user_version = 1"
        XCTAssertEqual(sqlite3_exec(db, old, nil, nil, nil), SQLITE_OK); sqlite3_close(db)
        for round in 0..<2 {
            let store = try DiskStore(folder: folder), list = store.loadAll().sorted { $0.id < $1.id }
            XCTAssertNil(store.recovered); XCTAssertEqual(list.map(\.body), ["çay | süt", "old"]); XCTAssertEqual(list.map(\.pinned), [true, false]); XCTAssertTrue(list[1].archivedByPad)
            XCTAssertEqual(list[0].colour, round == 0 ? nil : .rose)
            var n = list[0]; n.colour = .rose; store.save(n); store.flush()
        }
    }
}
