import Carbon.HIToolbox
import XCTest
@testable import DesktopPad

final class ExportTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws { dir = FileManager.default.temporaryDirectory.appendingPathComponent("pad-unit-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: dir.appendingPathComponent("images"), withIntermediateDirectories: true) }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }
    func note(_ body: String, archived: Bool = false) -> Note { Note(id: UUID().uuidString, body: body, created: Date(timeIntervalSince1970: 1_000_000), edited: Date(timeIntervalSince1970: 2_000_000), position: 1, archived: archived ? Date() : nil) }

    func testFilesHoldTheExactText() throws {
        let image = "\(UUID().uuidString).png"; try Data([7]).write(to: dir.appendingPathComponent("images/\(image)"))
        let bodies = ["Çay ☕️", "a/b: *c*?\nx", "A/B: c", "Pic\n![](images/\(image))", "- [ ] ", ""]
        let r = try Export.write(bodies.map { note($0) } + [note("Old\n![](images/\(image))", archived: true), note("Lost\n![](images/\(UUID().uuidString).png)")], images: dir.appendingPathComponent("images"), into: dir)
        XCTAssertEqual(r.notes, 6); XCTAssertEqual(r.missingImages, 1)
        let read = { try String(contentsOf: r.folder.appendingPathComponent($0), encoding: .utf8) }
        XCTAssertEqual(try read("Çay ☕️.md"), "Çay ☕️\n"); XCTAssertEqual(try read("a b c.md"), "a/b: *c*?\nx\n"); XCTAssertEqual(try read("A B c 2.md"), "A/B: c\n")
        XCTAssertTrue(try read("Archive/Old.md").contains("](../images/\(image))")); XCTAssertEqual(try Data(contentsOf: r.folder.appendingPathComponent("images/\(image)")), Data([7]))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: r.folder.appendingPathComponent("Old.md").path.replacingOccurrences(of: "Old.md", with: "Pic.md"))[.modificationDate] as? Date, Date(timeIntervalSince1970: 2_000_000))
    }
    func testNothingIsLeftWhenItFails() throws {
        let place = dir.appendingPathComponent("p"); try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let image = "\(UUID().uuidString).png", locked = dir.appendingPathComponent("images/\(image)"); try Data([7]).write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        XCTAssertThrowsError(try Export.write([note("a\n![](images/\(image))")], images: dir.appendingPathComponent("images"), into: place))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: place.path), [])
    }
    func testShortcuts() {
        XCTAssertNil(Shortcut.standard.problem); XCTAssertEqual(Shortcut.standard.flags, [.control, .option])
        XCTAssertNil(Shortcut(key: kVK_F13).problem); XCTAssertEqual(Shortcut(key: kVK_ANSI_N).problem, "Hold ⌃, ⌥ or ⌘ as well.")
        XCTAssertEqual(Shortcut(key: kVK_Space, control: true, option: true, shift: true, command: true).text, "⌃⌥⇧⌘Space")
        for bad in [Shortcut(key: kVK_ANSI_C, command: true), Shortcut(key: kVK_ANSI_C, shift: true, command: true), Shortcut(key: kVK_ANSI_A), Shortcut(key: kVK_ANSI_A, option: true), Shortcut(key: 63, control: true)] { XCTAssertNotNil(bad.problem, bad.text) }
        let s = Shortcut(key: kVK_LeftArrow, option: true, command: true); XCTAssertEqual(try JSONDecoder().decode(Shortcut.self, from: JSONEncoder().encode(s)), s)
    }
}
