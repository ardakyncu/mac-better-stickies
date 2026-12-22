import AppKit
// Drives a debug build of the app through its test hook, with throwaway notes and settings.
// usage: selftest build/debug/DesktopPad.app focus|editing|tables|themes|notes|windows|saving|sync|extras|intro|keyboard|voiceover|look [folder for pictures]
// Every group except "focus" keeps its windows invisible and never takes the keyboard.
let app = URL(fileURLWithPath: CommandLine.arguments[1]), group = CommandLine.arguments[2]
/// The sync group runs two copies of the app, as if on two Macs.
var dir = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-\(group)-\(getpid())")
let shared = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-shared-\(getpid())"), firstDir = dir
var other: NSRunningApplication?
/// Talks to the other copy from now on.
func swap() { dir = dir == firstDir ? URL(fileURLWithPath: firstDir.path + "-b") : firstDir; let r = run; run = other; other = r }
try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
var suite: String { "local.desktoppad." + dir.lastPathComponent }
var hook: Notification.Name { .init("local.desktoppad.test." + dir.lastPathComponent) }
setvbuf(stdout, nil, _IOLBF, 0)
var run: NSRunningApplication!, fails = 0
func wait(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
func post(_ c: String) { DistributedNotificationCenter.default().postNotificationName(hook, object: c, userInfo: nil, deliverImmediately: true) }
func ask(_ c: String, _ tries: Int = 60) -> [String: Any] {
    let f = dir.appendingPathComponent("state.json"); try? FileManager.default.removeItem(at: f); post(c)
    for _ in 0..<tries { wait(0.05); if let d = try? Data(contentsOf: f), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { return o } }
    return [:] }
func send(_ c: String) -> [String: Any] {
    let r = ask(c); if r.isEmpty { fails += 1; print("FAIL no reply to", c.prefix(20)); if kill(run.processIdentifier, 0) != 0 { print("FAIL the app is gone"); exit(1) } }; return r }
func launch(activates: Bool = false) {
    let c = NSWorkspace.OpenConfiguration(); c.activates = activates; c.createsNewApplicationInstance = true; c.addsToRecentItems = false
    c.environment = ["focus"].contains(group) ? ["PAD_DIR": dir.path] : ["PAD_DIR": dir.path, "PAD_QUIET": "1", "PAD_SYNC": shared.path, "PAD_MAC": dir == firstDir ? "aa" : "bb"].merging(group == "intro" ? ["PAD_INTRO": "1"] : [:]) { a, _ in a }; run = nil
    NSWorkspace.shared.openApplication(at: app, configuration: c) { a, e in DispatchQueue.main.async { run = a; if let e { print("launch error", e); exit(1) } } }
    while run == nil { wait(0.05) }
    for _ in 0..<20 { if !ask("state", 8).isEmpty { return } }
    print("FAIL app did not answer"); exit(1) }
func gone() { let p = run.processIdentifier; let end = Date() + 5
    while kill(p, 0) == 0, !run.isTerminated { if Date() > end { check("the app quits within 5 seconds", false); return }; wait(0.02) } }
func crash() { kill(run.processIdentifier, SIGKILL); gone() }
func check(_ n: String, _ ok: Bool, _ x: Any = "") { print(ok ? "PASS" : "FAIL", n, x); if !ok { fails += 1 } }
func frame(_ s: [String: Any]) -> [Double] { (s["frame"] as? [Double]) ?? [] }
func db(_ sql: String) -> String {
    let p = Process(), out = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3"); p.arguments = ["-readonly", dir.appendingPathComponent("notes.db").path, sql]; p.standardOutput = out
    try! p.run(); let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); return String(decoding: d, as: UTF8.self).trimmingCharacters(in: .newlines) }
extension Dictionary where Key == String, Value == Any {
    var rows: [String] { self["rows"] as? [String] ?? [] }
    var checks: [Bool] { self["checks"] as? [Bool] ?? [] }
    var buttons: [String] { self["buttons"] as? [String] ?? [] }
    var windows: [[String: Any]] { self["windows"] as? [[String: Any]] ?? [] }
    var sel: [Int] { self["sel"] as? [Int] ?? [] }
    func count(_ k: String) -> Int { self[k] as? Int ?? -1 }
    func str(_ k: String) -> String { self[k] as? String ?? "" }
    func on(_ k: String) -> Bool { self[k] as? Bool ?? false }
}
func same<T: Equatable>(_ n: String, _ got: T, _ want: T) { check(n, got == want, got == want ? "" : "\n   got:  \(got)\n   want: \(want)") }
func layers(_ o: CGWindowListOption = .optionOnScreenOnly) -> [(Int, Int)] { (CGWindowListCopyWindowInfo([o], kCGNullWindowID) as! [[String: Any]]).map { ($0[kCGWindowNumber as String] as! Int, $0[kCGWindowLayer as String] as! Int) } }


let front = { NSWorkspace.shared.frontmostApplication?.localizedName ?? "" }
let before = front(), t0 = Date()
var s: [String: Any] = [:]
switch group {
case "focus":
    launch(activates: true); wait(0.5); s = send("state")
    check("opened like a double-click: does not keep the keyboard", !s.on("key") && s.str("place") == "desktop" && front() == before, front())
    run.terminate(); gone(); launch(); s = send("add:hello")
    let win = s["window"] as? Int ?? -1, icon = Int(CGWindowLevelForKey(.desktopIconWindow))
    check("window server: one layer above icons", layers(.optionAll).first { $0.0 == win }?.1 == icon + 1)
    check("shortcut registered", s.on("hotKey"))
    for i in 1...2 {
        s = send("toggle"); let l = layers()
        check("forward \(i): cursor in the new note, other app still active", s.on("key") && s.str("focus") == "note" && s.str("draft") == "" && NSRunningApplication(processIdentifier: run.processIdentifier)?.isActive == false && front() == before && NSWorkspace.shared.menuBarOwningApplication?.localizedName == before, front())
        check("  above every normal window", (l.firstIndex { $0.0 == win } ?? .max) < (l.firstIndex { $0.1 == 0 } ?? 0))
        s = send(i == 1 ? "key:esc" : "toggle")
        check("back \(i): keyboard released", s.str("place") == "desktop" && !s.on("key") && front() == before)
    }
    _ = send("toggle"); _ = send("type:real keys"); s = send("key:return")
    same("typing through the real event queue", s.rows, ["real keys\n", "hello"])
    _ = send("type:!"); s = send("key:cmd+z"); same("Command-Z through the menu", s.rows.first ?? "", "real keys\n")
    _ = send("hover:hello"); s = send("press:Pull out"); s = send("click:hello")
    check("clicking a pulled-out note gives it the keyboard, pad goes back", s.windows.first?["key"] as? Bool == true && s.str("place") == "desktop" && front() == before)
    s = send("key:esc"); check("Esc releases the keyboard, note stays visible", s.windows.first?["key"] as? Bool == false && s.windows.first?["onScreen"] as? Bool == true && front() == before)
    _ = send("front"); s = send("menu:Send Pad to Desktop")
    check("the menu offers to send the pad back", (s["menu"] as? [String] ?? []).prefix(2) == ["Send Pad to Desktop", "Hide Pad"], s["menu"] ?? "")
    check("  and it goes back and stays there", s.str("place") == "desktop" && s.on("visible") && !s.on("key"))
    s = send("menu:Bring Pad to Front"); check("the menu brings it to the front, ready to type", s.str("place") == "front" && s.on("key") && s.str("focus") == "note", s["menu"] ?? "")
    s = send("menu:"); check("closing the menu without choosing changes nothing", s.str("place") == "front" && s.on("key"))
    s = send("menu:Hide Pad"); check("the menu hides the pad", !s.on("visible") && !s.on("key") && front() == before)
    s = send("menu:Show Pad"); check("and shows it again", (s["menu"] as? [String] ?? []).first == "Show Pad" && !(s["menu"] as? [String] ?? []).contains("Hide Pad") && s.on("visible") && s.on("key") && s.str("place") == "front", s["menu"] ?? "")
    s = send("openmenu"); check("Command-K opens the real menu, and the pad stays in front", (s["menu"] as? [String] ?? []).contains("Checklist") && s.on("stayed") && s.on("key") && s.str("place") == "front", [s["menu"] ?? "", s.on("stayed"), s.on("key")])
    _ = send("type:[] real"); s = send("key:cmd+return"); same("Command-Return ticks through the real event queue", s.checks, [true]); s = send("key:cmd+shift+delete"); same("  and Command-Shift-Delete deletes", s.checks, []); s = send("key:cmd+z"); same("  Command-Z brings it back", s.checks, [true])
    s = send("key:cmd+comma"); check("Command-comma gives Appearance the keyboard, and the pad stays", s.on("panel") && !s.on("key") && s.str("place") == "front"); s = send("panelkey:esc"); wait(0.3); s = send("state"); check("  closing it gives the keyboard back", !s.on("panel") && s.str("place") == "front" && s.on("key"), [s.on("panel"), s.str("place"), s.on("key")])
    _ = send("menu:Hide Pad"); s = send("toggle"); check("the shortcut also brings back a hidden pad", s.on("visible") && s.on("key")); _ = send("key:esc")

case "editing":
    launch(); s = send("state"); same("nothing is active while the pad rests on the desktop", s.str("focus"), ""); s = send("front")
    same("the pad opens with the cursor in an empty new note", [s.str("focus"), s.str("draft"), "\(s.rows.count)"], ["note", "", "0"]); check("  which can start as a checklist or code", s.buttons.contains("Checklist") && s.buttons.contains("Code") && !s.buttons.contains("Pull out"), s.buttons)
    s = send("type:Shopping"); same("typing writes the note", s.rows, ["Shopping"]); check("  now it has its own icons", s.buttons.contains("Pull out"))
    s = send("key:return"); s = send("type:[] milk"); same("[] starts a checklist", s.rows[0], "Shopping\n- [ ] milk")
    s = send("key:return"); s = send("type:eggs"); same("Return adds the next box", s.rows[0], "Shopping\n- [ ] milk\n- [ ] eggs"); same("two boxes", s.checks, [false, false])
    s = send("press:eggs"); same("clicking a box ticks it", s.rows[0], "Shopping\n- [ ] milk\n- [x] eggs"); same("  shown as ticked", s.checks, [false, true])
    s = send("key:cmd+z"); same("undo unticks", s.checks, [false, false])
    s = send("key:cmd+shift+z"); same("redo ticks", s.checks, [false, true])
    s = send("key:return"); s = send("key:return"); same("Return on an empty item ends the list", s.rows[0], "Shopping\n- [ ] milk\n- [x] eggs\n")
    s = send("type:- a"); s = send("key:tab"); same("Tab indents a list", s.rows[0].components(separatedBy: "\n").last!, "  - a")
    s = send("key:shift+tab"); same("Shift-Tab outdents", s.rows[0].components(separatedBy: "\n").last!, "- a")
    s = send("key:left"); let at = s.sel[0]; s = send("key:left"); check("the cursor skips the hidden list symbols", s.sel[0] == at - 3, "\(at) -> \(s.sel[0])")
    s = send("key:right"); same("  and skips back", s.sel[0], at)
    s = send("key:delete"); same("Backspace at the start makes it plain text", s.rows[0].components(separatedBy: "\n").last!, "a")
    s = send("key:cmd+a"); s = send("key:delete"); same("everything can be erased", s.str("draft"), "")
    s = send("type:make me bold"); s = send("key:cmd+a"); s = send("key:cmd+b"); same("Command-B", s.rows[0], "**make me bold**")
    s = send("key:cmd+b"); same("Command-B again removes it", s.rows[0], "make me bold")
    s = send("key:cmd+i"); same("Command-I", s.rows[0], "_make me bold_"); _ = send("key:cmd+i"); _ = send("key:right")
    s = send("key:return"); s = send("type:```sh"); s = send("key:return"); same("``` and Return makes a code block", s.str("focus"), "code")
    s = send("type:ls | wc"); s = send("key:return"); s = send("key:tab"); s = send("type:- [ ] x"); same("code stays as typed", s.rows[0], "make me bold\n```sh\nls | wc\n  - [ ] x\n```"); same("  no boxes in code", s.checks, [])
    s = send("press:Copy code"); same("copy code", s.str("clip"), "ls | wc\n  - [ ] x"); same("  says so", s.str("footer"), "Code copied")
    s = send("key:down"); same("Down below code adds a text line", s.str("focus"), "note"); s = send("type:after"); same("  that can be written in", s.rows[0], "make me bold\n```sh\nls | wc\n  - [ ] x\n```\nafter")
    s = send("clipimage"); _ = send("key:return"); s = send("key:cmd+v"); check("pasting an image", s.rows[0].contains("after\n![](images/"), s.rows[0].suffix(60))
    same("  stored in its folder", try! FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("images").path).count, 1)
    s = send("key:cmd+z"); check("undo removes it", !s.rows[0].contains("images/"), s.rows[0].suffix(30)); _ = send("key:cmd+v"); _ = send("type:below"); s = send("press:Remove image"); same("removing an image keeps the cursor", s.str("focus"), "note"); _ = send("key:cmd+z"); _ = send("key:cmd+z"); _ = send("key:cmd+z")
    _ = send("clip:one\r\n[ ] two\n```\ncode\n```\nend"); _ = send("key:cmd+n"); s = send("key:cmd+v")
    same("pasting Markdown with code", s.rows[0], "one\n- [ ] two\n```\ncode\n```\nend"); same("  one box", s.checks, [false]); check("  code block has its button", s.buttons.contains("Copy code"))
    same("  cursor lands after the pasted text", s.str("text"), "end")
    _ = send("hover:one"); _ = send("press:More"); s = send("press:Markdown"); same("Markdown source", s.str("focus"), "source"); same("  shows everything", s.str("text"), s.rows[0])
    _ = send("press:Copy as Markdown"); s = send("press:Done"); same("  and back", s.str("focus"), "note"); same("  copied", s.str("clip"), s.rows[0])
    _ = send("hover:one"); _ = send("press:More"); s = send("press:Checklist"); same("checklist icon", s.rows[0].components(separatedBy: "\n").last!, "- [ ] end")
    _ = send("hover:one"); _ = send("press:More"); s = send("press:Code"); same("code icon", s.str("focus"), "code"); s = send("key:delete"); same("Backspace removes an empty code block", s.rows[0].components(separatedBy: "\n").last!, "- [ ] end")
    _ = send("key:cmd+n"); _ = send("type:x"); s = send("key:delete"); s = send("key:esc"); same("an emptied new note adds nothing", s.rows.count, 2)
    _ = send("click:one"); _ = send("key:cmd+a"); _ = send("key:delete"); s = send("key:cmd+a"); _ = send("key:delete"); _ = send("key:esc"); s = send("state"); check("the pad never keeps an empty note", !s.rows.contains(""), s.rows)
    s = send("front"); let n = s.rows.count; s = send("press:Checklist"); same("a new note can start as a checklist", [s.str("draft"), "\(s.checks.count)"], ["- [ ] ", "\(s.checks.count)"]); s = send("key:esc"); same("  an unused checklist adds nothing", [s.rows.count, s.str("draft").count], [n, 0])

case "tables":
    launch(); _ = send("front"); s = send("state"); check("a new note can start as a table", s.buttons.contains("Table"), s.buttons)
    let blank = "|  |  |\n| --- | --- |\n|  |  |\n|  |  |"
    s = send("press:Table"); same("the table icon", [s.str("draft"), s.str("focus"), s.str("cell")], [blank, "cell", "0,0"])
    s = send("key:esc"); same("  an unused table adds nothing", [s.rows.count, s.str("draft").count], [0, 0])
    _ = send("front"); _ = send("press:Table"); _ = send("type:Item"); s = send("key:tab"); same("Tab goes to the next cell", s.str("cell"), "0,1"); _ = send("type:Cost"); s = send("key:tab"); same("  and on to the next row", s.str("cell"), "1,0")
    _ = send("type:Train"); _ = send("key:tab"); s = send("type:48"); same("  written as Markdown", s.rows.first ?? "", "| Item | Cost |\n| --- | --- |\n| Train | 48 |\n|  |  |"); same("  total under the numbers", s["totals"] as? [String] ?? [], ["Total", "48"])
    s = send("key:return"); same("Return goes down", s.str("cell"), "2,1"); s = send("type:132"); same("  total follows", (s["totals"] as? [String])?.last ?? "", "180"); s = send("key:tab"); same("Tab after the last cell adds a row", [s.str("cell"), "\(s.rows[0].components(separatedBy: "\n").count)"], ["3,0", "5"])
    s = send("key:up"); same("Up", s.str("cell"), "2,0"); s = send("type:Hotel"); s = send("key:left"); same("Left moves in the text", [s.str("cell"), "\(s.sel[0])"], ["2,0", "4"]); _ = send("key:right"); s = send("key:right"); same("Right at the end goes to the next cell", [s.str("cell"), "\(s.sel[0])"], ["2,1", "0"]); s = send("key:left"); same("  Left goes back", [s.str("cell"), "\(s.sel[0])"], ["2,0", "5"])
    s = send("key:shift+tab"); same("Shift-Tab", s.str("cell"), "1,1"); s = send("cell:3,0"); same("clicking a cell", [s.str("cell"), s.str("text")], ["3,0", ""]); _ = send("type:Lunch"); _ = send("key:tab"); s = send("type:56"); let three = "| Item | Cost |\n| --- | --- |\n| Train | 48 |\n| Hotel | 132 |\n| Lunch | 56 |"; same("three rows", s.rows[0], three)
    s = send("summary:average"); same("average", (s["totals"] as? [String]) ?? [], ["Average", "78" + (Locale.current.decimalSeparator ?? ".") + "67"]); same("  remembered in the note", s.rows[0], three + "\n<!-- total: average -->"); s = send("summary:none"); same("no total", (s["totals"] as? [String]) ?? [], ["", ""]); s = send("key:cmd+z"); s = send("key:cmd+z"); same("undo brings the total back", [s.rows[0], (s["totals"] as? [String])?.last ?? ""], [three, "236"]); same("  cursor stays in its cell", s.str("cell"), "3,1")
    _ = send("cell:1,1"); s = send("press:Sort by this column"); same("sort", s.rows[0], "| Item | Cost |\n| --- | --- |\n| Train | 48 |\n| Lunch | 56 |\n| Hotel | 132 |"); s = send("press:Sort by this column"); check("  and the other way round", s.rows[0].contains("--- |\n| Hotel | 132 |\n| Lunch"), s.rows[0]); _ = send("key:cmd+z"); s = send("key:cmd+z"); same("  undo", s.rows[0], three)
    let still = s["tableFrame"] as? [Double] ?? []; s = send("press:Add column"); same("add a column", [s.str("cell"), s.rows[0].components(separatedBy: "\n")[2]], ["1,2", "| Train | 48 |  |"]); s = send("press:Delete column"); same("  delete it", s.rows[0], three)
    s = send("press:Add row"); same("add a row", [s.str("cell"), s.rows[0].components(separatedBy: "\n")[3]], ["2,1", "|  |  |"]); s = send("press:Delete row"); same("  delete it", s.rows[0], three)
    s = send("key:esc"); check("leaving hides the icons", !s.buttons.contains("Add row") && s.str("cell") == ""); same("  and moves nothing", s["tableFrame"] as? [Double] ?? [], still); s = send("overtable"); check("pointing at the table shows them", s.buttons.contains("Add row") && s.buttons.contains("Copy table") && !s.buttons.contains("Delete row"), s.buttons)
    s = send("press:Copy table"); same("copy: plain text has tabs", s.str("clip"), "Item\tCost\nTrain\t48\nHotel\t132\nLunch\t56"); check("  and a real HTML table", s.str("html").contains("Train") && s.str("html").contains("132"), s.str("html").debugDescription)
    _ = send("front"); _ = send("type:Copy"); _ = send("key:return"); s = send("key:cmd+v"); same("pasting it below text", s.rows[0], "Copy\n" + three)
    _ = send("key:cmd+n"); _ = send("clip:Name\tHours\nAda\t3,5\nMina\t4\n"); s = send("key:cmd+v"); same("pasting cells from a spreadsheet", s.rows[0], "| Name | Hours |\n| --- | --- |\n| Ada | 3,5 |\n| Mina | 4 |"); same("  comma as decimal sign", (s["totals"] as? [String])?.last ?? "", "7,5"); same("  cursor in the table", s.str("focus"), "cell")
    _ = send("cell:1,1"); _ = send("clipsheet:1\t2\n3\t4\n5\t6"); s = send("key:cmd+v"); same("pasting cells into a cell fills from there", s.rows[0], "| Name | Hours |  |\n| --- | --- | --- |\n| Ada | 1 | 2 |\n| Mina | 3 | 4 |\n|  | 5 | 6 |")
    s = send("clip:two\nlines"); s = send("key:cmd+v"); check("text with line breaks stays in one cell", s.rows[0].hasSuffix("| 6two lines |"), s.rows[0].suffix(20)); s = send("type:a|b"); check("a | in a cell is safe", s.rows[0].hasSuffix("6two linesa\\|b |"), s.rows[0].suffix(24)); crash(); launch(); s = send("state"); check("  after a force quit too", s.rows.first?.hasSuffix("6two linesa\\|b |") == true, s.rows.first ?? "")
    _ = send("front"); _ = send("type:Costs"); _ = send("key:return"); _ = send("type:| Item | Price |"); s = send("key:return"); same("| a | b | and Return makes a table", [s.rows[0], s.str("cell")], ["Costs\n| Item | Price |\n| --- | --- |\n|  |  |", "1,0"])
    _ = send("type:|---|---|"); s = send("key:return"); same("typing the dashes changes nothing", [s.rows[0], s.str("cell")], ["Costs\n| Item | Price |\n| --- | --- |\n|  |  |", "1,0"]); _ = send("type:| Tea | 5 |"); s = send("key:return"); same("a row typed as Markdown fills the cells", [s.rows[0], s.str("cell")], ["Costs\n| Item | Price |\n| --- | --- |\n| Tea | 5 |\n|  |  |", "2,0"])
    s = send("key:return"); same("Return in an empty last row leaves the table", [s.str("focus"), s.rows[0]], ["note", "Costs\n| Item | Price |\n| --- | --- |\n| Tea | 5 |\n\n"]); s = send("type:after"); same("  text goes below, after a blank line", s.rows[0], "Costs\n| Item | Price |\n| --- | --- |\n| Tea | 5 |\n\nafter")
    _ = send("key:up"); s = send("key:up"); same("Up from the text goes into the table", s.str("cell"), "1,0"); _ = send("key:up"); s = send("key:up"); same("  and out at the top", s.str("text"), "Costs"); s = send("key:down"); same("  and in again", s.str("cell"), "0,0")
    s = send("press:Delete table"); same("delete table", s.rows[0], "Costs\nafter"); same("  the cursor stays in the note", [s.str("focus"), "\(s.sel[0])"], ["note", "6"]); s = send("key:cmd+z"); check("  undo", s.rows[0].contains("| Tea | 5 |"), s.rows[0])
    _ = send("hover:Costs"); s = send("press:Pull out"); s = send("press:Collapse this note"); same("the pill shows the total", s.windows.first?["pill"] as? String ?? "", "Costs | 5"); _ = send("press:Open this note"); _ = send("press:Return to the pad")
    _ = send("key:cmd+f"); s = send("type:tea"); same("search finds cells", s.rows.count, 1); _ = send("key:esc"); _ = send("key:cmd+f"); s = send("type:---"); same("  but not hidden dashes", s.rows.count, 0); _ = send("key:esc")
    _ = send("key:cmd+n"); _ = send("clip:# Plan\n\n| Day | What |\n|:---|---:|\n| Mon | **Pack** |\n\nDone"); s = send("key:cmd+v"); same("pasted Markdown keeps every character", s.rows[0], "# Plan\n\n| Day | What |\n|:---|---:|\n| Mon | **Pack** |\n\nDone"); same("  one table", (s["tableFrame"] as? [Double])?.count ?? 0, 4)
    _ = send("hover:Plan"); _ = send("press:More"); s = send("press:Markdown"); check("Markdown source shows the table as text", s.str("text").contains("|:---|---:|") && s.str("focus") == "source"); _ = send("press:Done")
    let wide = (1...9).map { "Column number \($0)" }.joined(separator: "\t"); _ = send("key:cmd+n"); _ = send("clip:" + wide + "\n" + wide); s = send("key:cmd+v"); let inside = (s["tableFrame"] as? [Double])?[2] ?? 0; check("a wide table scrolls inside the note", (s["tableWidth"] as? Double ?? 0) > inside && inside < 360, "\(s["tableWidth"] ?? 0) in \(inside)")
    let long = "Name\tValue\n" + (1...1000).map { "Row \($0)\t\($0),5" }.joined(separator: "\n"); _ = send("key:cmd+n"); _ = send("clip:" + long); var t = Date(); s = send("key:cmd+v"); print("  pasting 1,000 rows:", String(format: "%.2f s", Date().timeIntervalSince(t))); same("  total", (s["totals"] as? [String])?.last ?? "", "501000,0"); t = Date(); s = send("type:1234567890"); print("  typing 10 characters there:", String(format: "%.2f s, of which 0.12 is the test's own wait", Date().timeIntervalSince(t)))

case "themes":
    launch(); _ = send("add:Second note"); _ = send("add:First note"); _ = send("front"); s = send("type:Being written"); let h = s["heights"] as? [Double] ?? []
    same("starts plain", s.str("look"), "Plain auto system normal plain 0.0 false"); s = send("press:Appearance"); check("the icon opens the panel", s.on("panel") && s.on("beside") && s.str("place") == "front", s.buttons)
    same("  the cursor stays in the note", [s.str("focus"), s.str("text")], ["note", "Being written"])
    s = send("press:Sticky"); same("a theme applies at once", s.str("look"), "Sticky #ffe45c rounded normal plain 0.0 false"); _ = send("type:, still"); s = send("press:Ink"); same("  while writing", s.str("text"), "Being written, still"); check("  roomier text makes notes taller", (s["heights"] as? [Double] ?? []).last ?? 0 > h.last ?? 99, s["heights"] ?? "")
    s = send("press:Font: Mono"); s = send("press:Text size and spacing: Compact"); s = send("press:Notes: Cards"); same("every setting can be changed", s.str("look"), "Ink #141416 mono compact cards 0.0 false"); _ = send("look:paper=#336699"); s = send("look:clear=1"); s = send("look:font=Georgia"); same("  own paper, transparency and font", s.str("look"), "Ink #336699 Georgia compact cards 1.0 false")
    crash(); launch(); s = send("state"); same("the look survives a force quit", s.str("look"), "Ink #336699 Georgia compact cards 1.0 false")
    _ = send("front"); _ = send("press:Appearance"); s = send("key:esc"); check("Esc closes the panel first", !s.on("panel") && s.str("place") == "front"); s = send("key:esc"); same("  then sends the pad back", s.str("place"), "desktop"); _ = send("front"); _ = send("press:Appearance"); s = send("toggle"); check("the shortcut closes both", !s.on("panel") && s.str("place") == "desktop"); _ = send("front"); _ = send("press:Appearance"); s = send("collapse"); check("collapsing closes the panel", !s.on("panel")); _ = send("collapse")
    _ = send("front"); _ = send("hover:First note"); s = send("press:More"); check("no colours while they are off", !s.buttons.contains("Rose")); _ = send("press:Appearance"); s = send("press:Colour for each note: On"); _ = send("press:Close"); s = send("press:Rose"); check("a note gets a colour", (s["colours"] as? [String] ?? []).contains("rose"), s["colours"] ?? "")
    same("  saved", db("select body from notes where colour = 'rose'"), "First note"); _ = send("hover:First note"); _ = send("press:Pull out"); crash(); launch(); s = send("state"); same("  kept when pulled out", [s.windows.count, Int(db("select count(*) from notes where colour = 'rose'")) ?? 0], [1, 1]); _ = send("press:Return to the pad"); s = send("state"); check("  and back on the pad", (s["colours"] as? [String] ?? []).contains("rose"))
    _ = send("front"); _ = send("press:Appearance"); s = send("press:Back to default"); same("back to default", s.str("look"), "Plain auto system normal plain 0.0 false"); check("  colours are hidden, not lost", !(s["colours"] as? [String] ?? []).contains("rose") && db("select count(*) from notes where colour = 'rose'") == "1")
    same("no note changed", s.rows.sorted(), ["Being written, still", "First note", "Second note"])

case "pictures":
    launch(); let out = CommandLine.arguments[3]
    for t in ["Router settings are at `192.168.1.1`", "## Trip\nTrain at **14:00**, *window seat*. See [the site](https://example.com)\n- passport\n> Bring cash", "Weekend costs\n| Item | Cost |\n| --- | --- |\n| Train | 48 |\n| Hotel | 132 |", "Before Thursday\n- [x] Passport photos\n- [ ] Reply to Mina about the lease\n- [ ] Order printer ink"] { _ = send("add:" + t) }
    _ = send("size:360,700"); _ = send("hover:Before Thursday"); _ = send("press:Pin to top"); _ = send("front")
    for name in ["Plain", "Sticky", "Blueprint", "Ink", "Rose", "Moss"] { _ = send("look:theme=" + name); _ = send("render:light,\(out)/theme-\(name)") }
    for name in ["Plain", "Blueprint", "Ink"] { _ = send("look:theme=" + name); _ = send("front"); _ = send("render:light,\(out)/hint-\(name)-a"); _ = send("type:New note"); _ = send("render:light,\(out)/hint-\(name)-b"); _ = send("key:cmd+a"); _ = send("key:delete") }
    _ = send("look:theme=Plain"); _ = send("press:Appearance"); _ = send("press:Colour for each note: On"); _ = send("render:light,\(out)/panel"); _ = send("render:dark,\(out)/panel-dark"); _ = send("press:Close")
    for (t, c) in [("Before Thursday", "Yellow"), ("Weekend costs", "Plum"), ("Trip", "Sky")] { _ = send("hover:" + t); _ = send("press:More"); _ = send("press:" + c) }
    _ = send("hover:Trip"); _ = send("press:More"); _ = send("render:light,\(out)/colours"); _ = send("hover:Weekend costs"); _ = send("press:Pull out"); _ = send("render:dark,\(out)/colours-dark")
    // Clicking into text must not move it. The same words are drawn by two different systems.
    _ = send("look:theme=Plain"); for font in ["system", "serif", "rounded", "mono", "Georgia"] { _ = send("look:font=" + font); _ = send("cell:0,0"); _ = send("render:light,\(out)/cell-\(font)-c"); _ = send("cell:1,0"); _ = send("render:light,\(out)/cell-\(font)-a"); _ = send("cell:2,1"); _ = send("render:light,\(out)/cell-\(font)-b") }

case "notes":
    launch(); _ = send("front"); _ = send("type:first"); s = send("key:cmd+n"); same("Command-N finishes the note and starts a new one", [s.rows.joined(), s.str("draft"), s.str("focus")], ["first", "", "note"])
    s = send("type:second"); same("  the new one is on top", s.rows, ["second", "first"]); _ = send("hover:first"); _ = send("press:Pin to top"); _ = send("key:cmd+n"); s = send("type:third"); same("  above pinned notes while you write", s.rows, ["third", "first", "second"])
    s = send("click:second"); s = send("state"); same("leaving it puts it in its place", s.rows, ["first", "third", "second"]); same("  and a new empty one waits on top", s.str("draft"), ""); same("  while the cursor stays where you clicked", s.str("text"), "second")
    _ = send("key:esc"); same("only written notes are saved", db("select count(*) from notes"), "3"); _ = send("front"); _ = send("type:fourth"); crash(); launch(); s = send("state"); same("a half-written note survives a force quit", s.rows, ["first", "fourth", "third", "second"])
    s = send("front"); s = send("key:down"); same("Down goes from the new note to the first note", s.str("text"), "first"); s = send("key:up"); same("  and Up comes back", s.str("text"), ""); s = send("key:up"); same("  then on to search", s.str("focus"), "search"); s = send("type:zzz"); s = send("key:return"); same("Return in search adds nothing", [s.rows.count, s.str("query").count], [0, 3])
    _ = send("key:cmd+n"); s = send("state"); same("Command-N leaves search", [s.str("query"), s.str("focus"), "\(s.rows.count)"], ["", "note", "4"]); _ = send("key:esc")
    for t in ["first", "second", "third", "fourth"] { let a = send("hover:" + t), b = send("press:More"); s = send("press:Delete"); if s.rows.contains(t) { print("  not deleted:", t, a.buttons, b.buttons, s.buttons, s.rows, s.str("focus")) } }; wait(1.5)
    for t in ["Router at 192.168.1.1", "Café çeşme IŞIK", "Parking level 3", "Dentist 14:00"] { s = send("add:" + t) }
    same("newest first", s.rows, ["Dentist 14:00", "Parking level 3", "Café çeşme IŞIK", "Router at 192.168.1.1"])
    _ = send("hover:Router at 192.168.1.1"); s = send("press:Pin to top"); same("pin", s.rows[0], "Router at 192.168.1.1")
    _ = send("hover:Router at 192.168.1.1"); s = send("press:Unpin"); same("unpin", s.rows.last!, "Router at 192.168.1.1")
    s = send("grip:Router at 192.168.1.1,-140"); wait(0.2); s = send("state"); same("drag to the top", s.rows[0], "Router at 192.168.1.1")
    s = send("grip:Router at 192.168.1.1,60"); wait(0.2); s = send("state"); same("drag down one", s.rows[1], "Router at 192.168.1.1")
    _ = send("hover:Parking level 3"); _ = send("press:More"); s = send("press:Archive"); check("archive", !s.rows.contains("Parking level 3") && s.buttons.contains("Undo") == true, s.str("footer"))
    s = send("press:Undo"); check("undo archive", s.rows.contains("Parking level 3"))
    _ = send("hover:Parking level 3"); _ = send("press:More"); _ = send("press:Archive")
    _ = send("key:cmd+f"); s = send("type:level park"); same("search finds archived notes", s.rows, ["ARCHIVED Parking level 3"])
    s = send("press:Clear"); same("clear", s.rows.count, 3); s = send("type:isik"); same("Turkish and accents", s.rows, ["Café çeşme IŞIK"])
    s = send("key:down"); same("Down goes into the match", s.str("text"), "Café çeşme IŞIK"); s = send("key:up"); same("Up goes back to search", s.str("focus"), "search")
    s = send("key:esc"); same("Esc clears the search first", [s.str("query"), s.str("place")], ["", "front"]); s = send("key:esc"); same("  then sends the pad back", s.str("place"), "desktop")
    wait(1.5); s = send("press:1 archived note"); same("archive view", s.rows, ["ARCHIVED Parking level 3"]); s = send("press:Restore"); same("restore", s.rows, [String]()); s = send("press:Undo"); _ = send("press:Restore"); wait(1.5)
    s = send("press:Back to notes"); check("restored on top", s.rows.first == "Parking level 3", s.rows)
    _ = send("hover:Dentist 14:00"); _ = send("press:More"); s = send("press:Delete"); check("delete", !s.rows.contains("Dentist 14:00")); same("  still on disk while Undo is offered", db("select count(*) from notes where body like 'Dentist%'"), "1")
    s = send("press:Undo"); check("undo delete", s.rows.contains("Dentist 14:00"))
    _ = send("hover:Dentist 14:00"); _ = send("press:More"); _ = send("press:Delete"); wait(1.5); _ = send("state"); same("  gone from disk afterwards", db("select count(*) from notes where body like 'Dentist%'"), "0")
    _ = send("hover:Router at 192.168.1.1"); _ = send("press:Pin to top"); _ = send("key:esc"); _ = send("front"); _ = send("key:esc"); s = send("days:15"); same("tidy after 14 days keeps the pinned note", s.rows, ["Router at 192.168.1.1"]); check("  says so", s.str("footer").hasPrefix("2 notes untouched"), s.str("footer"))
    wait(1.5); s = send("state"); check("  message waits until the pad is in front", !s.str("footer").isEmpty); s = send("press:Undo"); same("  undo", s.rows.count, 3)

case "windows":
    launch(); _ = send("add:Trip\n- [x] a\n- [ ] b"); s = send("add:Plain note")
    let open = frame(s); s = send("collapse"); let c = frame(s)
    check("pad collapses to a pill, top-left fixed", c[3] == 38 && c[0] == open[0] && abs(c[1] + c[3] - open[1] - open[3]) < 1, c); same("  pill text", s.str("pill"), "Plain note | 2 notes")
    s = send("press:Open the pad"); same("clicking the pill opens it at the same place", frame(s), open)
    _ = send("hover:Trip"); s = send("press:Pull out"); same("pull out", s.windows.count, 1); same("  leaves the pad", s.rows, ["Plain note"])
    let w = s.windows.first?["frame"] as? [Double] ?? [0, 0, 0, 0]; check("  opens beside the pad", w[0] >= open[0] + open[2] || w[0] + w[2] <= open[0], w)
    s = send("press:Collapse this note"); same("  collapses with progress", s.windows.first?["pill"] as? String ?? "", "Trip | 1 of 2")
    crash(); launch(); s = send("state"); same("pulled out and collapsed after a force quit", [s.windows.count, s.windows.first?["collapsed"] as? Int ?? 9], [1, 1])
    let p = s.windows.first?["frame"] as? [Double] ?? [0, 0, 0, 0]; check("  at the same place", p[0] == w[0] && abs(p[1] + p[3] - w[1] - w[3]) < 1, p)
    _ = send("press:Open this note"); s = send("press:b"); s = send("press:Collapse this note"); same("  ticking updates the pill", s.windows.first?["pill"] as? String ?? "", "Trip | 2 of 2"); s = send("press:Open this note")
    _ = send("key:cmd+f"); s = send("type:trip"); same("search shows it as pulled out", s.rows, ["OUT Trip\n- [x] a\n- [x] b"]); s = send("press:Show"); same("  Show goes to it", s.str("text"), "Trip\n- [x] a\n- [x] b"); _ = send("key:esc")
    s = send("press:Return to the pad"); same("return to the pad", s.windows.count, 0); s = send("press:Clear"); check("  it is back", s.rows.count == 2, s.rows)
    for sc in NSScreen.screens {
        let v = sc.visibleFrame, x = (v.minX + 120).rounded(), y = (v.minY + 90).rounded()
        s = send("move:\(x),\(y)"); let m = frame(s); check("moves to \(sc.localizedName)", s.str("screen") == sc.localizedName && m[0] == x && m[1] == y, m)
        s = send("screens"); same("  stays after a display change", frame(s), m); crash(); launch(); s = send("state"); same("  and after a force quit", frame(s), m)
    }

    for order in ["before", "after"] {
        _ = send("front"); s = send("pick:\(order),Send Pad to Desktop"); check("menu, keyboard lost \(order) it opens: sends the pad back", s.str("place") == "desktop" && s.on("visible") && (s["menu"] as? [String] ?? []).prefix(2) == ["Send Pad to Desktop", "Hide Pad"], s["menu"] ?? "")
        s = send("pick:\(order),Bring Pad to Front"); check("  brings it to the front", s.str("place") == "front" && s.on("visible"))
        s = send("pick:\(order),Hide Pad"); check("  hides it", !s.on("visible")); s = send("pick:\(order),Show Pad"); check("  shows it again", s.on("visible") && s.str("place") == "front" && !(s["menu"] as? [String] ?? []).contains("Hide Pad"), s["menu"] ?? "")
    }
    _ = send("pick:after,Hide Pad"); s = send("toggle"); check("the shortcut brings back a hidden pad", s.on("visible") && s.str("place") == "front"); _ = send("key:esc")

case "saving":
    try! "old first line\nsecond\n".write(to: dir.appendingPathComponent("pad.txt"), atomically: true, encoding: .utf8)
    launch(); s = send("toggle"); same("text from the first version becomes a note", s.rows, ["old first line\nsecond"]); check("  the old file is kept", FileManager.default.fileExists(atPath: dir.appendingPathComponent("pad-imported.txt").path))
    var lost = 0
    for i in 0..<10 {
        _ = send("click:old first line"); post("type:|k\(i)"); wait(0.1); crash()
        if !db("select body from notes").contains("|k\(i)") { lost += 1 }
        launch()
    }
    same("force quit 0.1 s after typing, 10 times: lost", lost, 0)
    s = ask("seed:5000", 200) /* slow while other groups run */; wait(1); same("5,000 notes on disk", db("select count(*) from notes"), "5001"); run.terminate(); gone()
    var t = Date(); launch(); print("  start with 5,000 notes:", String(format: "%.2f s", Date().timeIntervalSince(t)))
    _ = send("key:cmd+f"); t = Date(); s = send("type:seed 49"); print("  typing 7 letters in search:", String(format: "%.2f s, of which 0.12 is the test's own wait", Date().timeIntervalSince(t)), s["count"] ?? "")
    check("  only a page of views exists", (s["views"] as? Int ?? 99) <= 30)
    let ps = Process(); ps.executableURL = URL(fileURLWithPath: "/bin/ps"); ps.arguments = ["-o", "rss=,%cpu=", "-p", "\(run.processIdentifier)"]; wait(2); try! ps.run(); ps.waitUntilExit()

case "sync":
    let pause = { wait(3) } // Longer than the app waits after typing, and long enough for the other copy to look.
    let list = { ((try? FileManager.default.contentsOfDirectory(atPath: shared.path)) ?? []).filter { $0.hasSuffix(".md") }.sorted() }
    launch(); s = send("add:Milk"); wait(1.5); same("nothing leaves this Mac until sync is on", FileManager.default.fileExists(atPath: shared.path), false)
    s = send("sync:on"); same("turning it on says so", s.str("footer"), "Sync is on"); pause(); same("the note is a file now", list().map { $0.hasPrefix("Milk ") }, [true])
    swap(); try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    launch(); _ = send("add:Bread"); _ = send("sync:on"); pause(); s = send("state"); same("the second Mac gets the note and keeps its own", s.rows.sorted(), ["Bread", "Milk"])
    swap(); s = send("state"); same("and the first Mac gets the other one", s.rows.sorted(), ["Bread", "Milk"]); check("status", s.str("sync").hasPrefix("Up to date"), s.str("sync"))
    _ = send("click:Milk"); _ = send("type: and eggs"); swap(); pause(); s = send("state"); check("typing arrives", s.rows.contains("Milk and eggs"), s.rows)
    // The first Mac still has its cursor in that note when a change arrives.
    _ = send("click:Milk"); _ = send("key:return"); _ = send("type:Jam"); swap(); pause(); s = send("state")
    same("a change arrives in the note you are in, and the cursor stays", [s.str("text"), "\(s.sel)", s.str("focus")], ["Milk and eggs\nJam", "[13, 0]", "note"])
    s = send("type:!"); check("  and typing goes on there", s.rows.contains("Milk and eggs!\nJam"), s.rows)
    s = send("key:cmd+z,cmd+z"); check("  Undo goes back before the change", s.rows.contains("Milk and eggs"), s.rows); _ = send("key:cmd+shift+z,cmd+shift+z"); pause()
    // Both write in the same note before they hear from each other.
    post("click:Milk"); wait(0.2); post("type: A"); swap(); post("click:Milk"); wait(0.2); post("type: B"); wait(4); s = send("state"); let mine = s.rows.sorted(); swap(); s = send("state")
    same("both Macs end up the same", s.rows.sorted(), mine); let all = mine.joined(separator: "\n---\n"); check("  with both versions", all.contains(" A") && all.contains(" B"), mine)
    _ = send("key:esc"); s = send("clipimage"); _ = send("front"); _ = send("key:cmd+n"); _ = send("key:cmd+v"); s = send("type:A picture"); _ = send("key:esc"); pause()
    let pictures = { (d: URL) in ((try? FileManager.default.contentsOfDirectory(atPath: d.appendingPathComponent("images").path)) ?? []).filter { $0.hasSuffix(".png") } }
    same("a picture travels too", pictures(firstDir), pictures(URL(fileURLWithPath: firstDir.path + "-b"))); same("  one", pictures(shared).count, 1)
    _ = send("hover:Bread"); _ = send("press:More"); _ = send("press:Delete"); swap(); wait(0.8); s = send("state"); check("deleting waits while Undo is there", s.rows.contains("Bread")); pause(); s = send("state"); check("  then the note goes on the other Mac too", !s.rows.contains("Bread"), s.rows)
    // Quit straight after typing.
    _ = send("add:Last words"); run.terminate(); gone(); check("the last change leaves before the app quits", list().contains { $0.hasPrefix("Last words ") }, list())
    swap(); post("click:Milk"); wait(0.2); post("type:|crash"); wait(0.1); crash(); launch(); pause(); check("sync is still on after a force quit, and nothing is lost", list().contains { (try? String(contentsOf: shared.appendingPathComponent($0), encoding: .utf8))?.contains("|crash") == true })
    s = send("sync:off"); check("turning it off keeps everything", s.rows.contains("Last words") && !list().isEmpty && s.str("sync") == "Off", s.str("footer")); _ = send("add:Private"); wait(2); check("  and new notes stay here", !list().contains { $0.hasPrefix("Private") })
    try? FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: shared.path); s = send("sync:on"); wait(3); s = send("state"); check("no permission: it says what to do", s.str("footer").contains("System Settings"), s.str("footer"))
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shared.path)
    swap(); try? FileManager.default.removeItem(at: dir); UserDefaults.standard.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: URL(fileURLWithPath: NSHomeDirectory() + "/Library/Preferences/\(suite).plist")); swap()
    try? FileManager.default.removeItem(at: shared)

case "extras":
    /// Sends a command and waits for the message it leads to, which only shows for a second.
    let message = { (c: String) -> [String: Any] in _ = send("state"); var r = send(c); for _ in 0..<30 where r.str("footer").isEmpty { r = send("state") }; return r }
    launch(); let place = dir.appendingPathComponent("out"); try! FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
    let files = { ((try? FileManager.default.subpathsOfDirectory(atPath: place.path)) ?? []).sorted() }
    for t in ["## Trip\n- [ ] passport", "trip", "Weekend costs\n| Item | Cost |\n|---|---|\n| Hotel | 132 |", "Old idea"] { _ = send("add:" + t) }
    _ = send("clipimage"); _ = send("front"); _ = send("key:cmd+v"); _ = send("type:A picture"); _ = send("key:esc")
    _ = send("hover:Old idea"); _ = send("press:More"); _ = send("press:Archive"); wait(1.5)
    s = message("export:" + place.path); same("export says how many", s.str("footer"), "5 notes exported")
    let first = files(), top = first.first ?? ""; same("  one readable file per note, archived ones apart", first.filter { $0.hasSuffix(".md") }.map { String($0.dropFirst(top.count + 1)) }, ["A picture.md", "Archive/Old idea.md", "Trip.md", "Weekend costs.md", "trip 2.md"].sorted())
    same("  with the picture", first.filter { $0.hasSuffix(".png") }.count, 1)
    _ = send("export:" + place.path); wait(0.7); same("a second export writes over nothing", files().count, 2 * first.count)
    s = message("export:/System"); same("a place that is not allowed is reported", s.str("footer"), "The notes could not be exported")

    let keys = { (s: [String: Any]) in s["shortcut"] as? [String] ?? [] }
    s = send("shortcut:show"); same("the window shows the shortcut, which rests meanwhile", [keys(s)[0], keys(s)[3]], ["⌃⌥N", "false"]); let out = CommandLine.arguments[3]; _ = send("render:light,\(out)/shortcut"); _ = send("render:dark,\(out)/shortcut-dark")
    for (press, why) in [("45", "Hold"), ("45,shift", "Hold"), ("45,opt", "types a character"), ("8,cmd", "Other apps"), ("20,cmd,shift", "macOS already uses"), ("53,cmd", "cannot be used")] { s = send("shortcut:" + press); check("refused: " + press, keys(s)[2] == "⌃⌥N" && keys(s)[1].contains(why) && !keys(s)[1].hasPrefix("Saved"), keys(s)[1]) }
    _ = send("render:light,\(out)/shortcut-refused")
    s = send("shortcut:97,ctrl,shift"); check("a new one is saved", keys(s)[2] == "⌃⇧F6" && keys(s)[1].hasPrefix("Saved"), keys(s)); s = send("shortcut:53"); same("Esc closes the window, and it works", Array(keys(s).suffix(3)), ["⌃⇧F6", "true", "false"])
    crash(); launch(); s = send("state"); same("it survives a force quit", Array(keys(s).suffix(3)), ["⌃⇧F6", "true", "false"])
    _ = send("shortcut:show"); s = send("press:No shortcut"); same("none", keys(s)[2], "none"); _ = send("shortcut:hide"); crash(); launch(); s = send("state"); same("  stays none", Array(keys(s).suffix(3)), ["none", "false", "false"])
    _ = send("shortcut:show"); _ = send("press:Back to ⌃⌥N"); s = send("shortcut:hide"); same("back to the first one", Array(keys(s).suffix(3)), ["⌃⌥N", "true", "false"])

case "intro":
    let shown = { (s: [String: Any]) in s["intro"] as? [String] ?? [] }, line = { (s: [String: Any], i: Int) in shown(s).indices.contains(i) ? shown(s)[i] : "" }, start = ["Three things to try", "Press ⌃⌥N", "Write something", "Press Esc"], out = CommandLine.arguments[3]
    launch(); s = send("state"); same("the first start shows three things to try", shown(s), start); check("  and leaves the pad on the desktop", s.str("place") == "desktop"); _ = send("render:light,\(out)/intro"); _ = send("render:dark,\(out)/intro-dark")
    crash(); launch(); s = send("state"); same("it comes back when it was not finished", shown(s), start)
    s = send("toggle"); same("opening the pad ticks the first", line(s, 1), "✓ Press ⌃⌥N"); s = send("type:a"); same("writing ticks the second", line(s, 2), "✓ Write something"); _ = send("render:light,\(out)/intro-half")
    s = send("key:esc"); same("Esc ticks the last", shown(s), ["You know the pad now", "✓ Press ⌃⌥N", "✓ Write something", "✓ Press Esc"]); _ = send("render:light,\(out)/intro-done"); s = send("press:Done"); same("Done closes it", shown(s), [])
    crash(); launch(); s = send("state"); same("it does not come back", shown(s), []); s = send("pick:after,Show Introduction"); same("the menu shows it again", shown(s), start)
    s = send("press:Open at login"); s = send("press:Skip"); same("Skip closes it", shown(s), []); _ = send("shortcut:show"); _ = send("press:No shortcut"); _ = send("shortcut:hide"); s = send("intro"); same("without a shortcut it says to click", line(s, 1), "Click the pad")

case "keyboard":
    let menu = { (s: [String: Any]) in s["commands"] as? [String] ?? [] }
    launch(); for t in ["third", "second\n- [ ] milk\n- [x] eggs", "first"] { _ = send("add:" + t) }
    s = send("front"); same("an empty new note offers what it can start with", menu(s), ["Checklist", "Table", "Code", "Pad"])
    s = send("key:down"); same("a note offers everything its icons do", menu(s), ["Pin to Top", "Move Down", "Pull Out", "Checklist", "Table", "Code", "Edit as Markdown", "Archive", "Delete", "Pad"])
    s = send("key:cmd+ctrl+down"); same("move down", s.rows.map { String($0.prefix(5)) }, ["secon", "first", "third"]); same("  VoiceOver says where it is", s.str("voice"), "2 of 3"); same("  the cursor stays in it", s.str("text"), "first")
    s = send("key:cmd+ctrl+down"); s = send("key:cmd+ctrl+down"); same("  not past the end", s.rows.last ?? "", "first"); s = send("key:cmd+ctrl+up"); s = send("key:cmd+ctrl+up"); same("move up", s.rows[0], "first")
    s = send("key:down,down"); same("no box on the first line", menu(s).contains("Tick"), false); s = send("key:down"); check("a box can be ticked", menu(s).first == "Tick", menu(s)); s = send("key:cmd+return"); same("  with Command-Return", s.checks, [true, true]); same("  which is said", s.str("voice"), "Ticked"); s = send("key:cmd+return"); same("  and unticked", s.checks, [false, true])
    s = send("key:cmd+p"); check("pin", s.rows[0].hasPrefix("second") && menu(s).contains("Unpin"), s.rows); s = send("key:cmd+p"); check("unpin", menu(s).contains("Pin to Top"))
    _ = send("key:cmd+n"); s = send("key:down"); let top = s.rows[0]; s = send("key:cmd+ctrl+a"); same("archive: gone from the pad", s.rows.contains(top), false); check("  the cursor is in the next note, and Undo is offered aloud", s.str("focus") == "note" && s.str("text") != "" && s.str("voice") == "Moved to the archive. Command Z brings it back.", [s.str("text"), s.str("voice")])
    s = send("key:cmd+z"); same("  Command-Z brings it back", s.rows[0], top)
    _ = send("key:cmd+n"); s = send("key:down"); s = send("key:cmd+shift+delete"); same("delete", s.count("count"), 2); _ = send("type:x"); s = send("key:cmd+z"); same("  after typing, Command-Z takes back the typing", s.count("count"), 2); wait(1.5)
    _ = send("key:cmd+n"); _ = send("key:down"); s = send("key:cmd+ctrl+a"); wait(1.5); _ = send("key:cmd+n"); _ = send("key:down"); s = send("key:cmd+ctrl+a"); same("no notes left", s.count("count"), 0); wait(1.5)
    s = send("key:cmd+shift+a"); check("the archive opens with its first note selected", s.str("focus").hasPrefix("row ") && s.str("voice") == "Archive, 2 notes", [s.str("focus"), s.str("voice")]); _ = send("render:light,\(CommandLine.arguments[3])/keyboard-archive")
    let one = s.str("focus"); s = send("key:down"); check("arrows go through it", s.str("focus").hasPrefix("row ") && s.str("focus") != one); s = send("key:up"); same("  and back", s.str("focus"), one); s = send("key:up"); same("  up to the search line", s.str("focus"), "search")
    s = send("key:down"); s = send("key:return"); same("Return restores", s.rows.count, 1); check("  and selects the next one", s.str("focus").hasPrefix("row ")); s = send("key:delete"); check("Delete deletes, then the search line has the cursor", s.rows.isEmpty && s.str("focus") == "search", s.str("focus")); s = send("key:cmd+shift+a"); same("back to the notes", [s.count("count"), s.str("focus") == "note" ? 1 : 0], [1, 1])
    _ = send("add:Costs\n| Item | Cost |\n|---|---|\n| Tea | 3 |"); _ = send("key:cmd+n"); _ = send("key:down"); s = send("key:down"); s = send("key:down"); same("in a table", s.str("focus"), "cell"); check("  it has its own menu", menu(s).contains("This Table"), menu(s))
    s = send("do:Add Row"); check("  add a row", s.rows[0].hasSuffix("| Tea | 3 |\n|  |  |") || s.rows[0].components(separatedBy: "\n").count == 5, s.rows[0]); s = send("do:Average"); check("  average", (s["totals"] as? [String] ?? []).first == "Average", s["totals"] ?? ""); s = send("do:Delete Table"); same("  delete the table", s.rows[0].contains("|"), false)
    s = send("key:cmd+o"); same("pull out", s.windows.count, 1); check("  the menu is now for that window", menu(s).contains("Return to the Pad"), menu(s)); s = send("key:cmd+w"); same("  Command-W returns it", s.windows.count, 0)
    _ = send("front"); _ = send("key:down"); _ = send("key:cmd+o"); s = send("key:cmd+tick"); check("next window goes to the pad", s.str("focus") == "note" && s.str("draft") == "" && s.str("text") == ""); s = send("key:cmd+tick"); check("  and back to the note", menu(s).contains("Return to the Pad")); _ = send("key:cmd+w"); _ = send("front")
    s = send("key:cmd+comma"); check("Command-comma opens Appearance", s.on("panel") && s["panelFocus"] as? String == "Plain", s["panelFocus"] ?? ""); s = send("panelkey:right"); s = send("panelkey:space"); check("  arrows and Space choose a theme", !s.str("look").hasPrefix("Plain"), [s.str("look"), s.str("panelFocus")])
    var seen: Set<String> = []; for _ in 0..<40 { s = send("panelkey:tab"); seen.insert(s.str("panelFocus")) }
    check("  Tab reaches everything", ["Close", "Back to default", "Plain", "Paper colour", "Transparency", "Other font", "Colour for each note: On"].allSatisfy(seen.contains) && seen.count >= 20, seen.sorted()); s = send("panelkey:esc"); same("  Esc closes only the panel", [s.on("panel"), s.str("place") == "front"], [false, true])
    _ = send("shortcut:show"); seen = []; for _ in 0..<4 { s = send("panelkey:tab"); seen.insert(s.str("panelFocus")) }; check("Tab reaches the buttons of the shortcut window", seen.isSuperset(of: ["No shortcut", "Close"]), seen); s = send("panelkey:esc"); _ = send("shortcut:hide")
    s = send("key:cmd+m"); same("collapse", s.on("collapsed"), true); s = send("key:cmd+m"); same("  and open", s.on("collapsed"), false); s = send("key:cmd+w"); same("Command-W sends the pad back", s.str("place"), "desktop")

case "voiceover":
    // Reads the app from outside, the way VoiceOver does.
    guard AXIsProcessTrusted() else { print("NOT RUN voiceover: this terminal may not read other apps (System Settings, Privacy & Security, Accessibility)"); fails += 1; break }
    func get(_ e: AXUIElement, _ k: String) -> Any? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil }
    func kids(_ e: AXUIElement) -> [AXUIElement] { get(e, "AXChildren") as? [AXUIElement] ?? [] }
    func line(_ e: AXUIElement) -> String { [get(e, "AXRole") as? String ?? "?", get(e, "AXDescription") as? String ?? get(e, "AXTitle") as? String ?? "", (get(e, "AXValue")).map { "\($0)" } ?? ""].joined(separator: "|") }
    func tree(_ e: AXUIElement) -> [(AXUIElement, String)] { let l = line(e); return [(e, l)] + (l.hasPrefix("AXScrollBar") ? [] : kids(e).flatMap(tree)) } // macOS handles the parts of a scroll bar itself.
    func actions(_ e: AXUIElement) -> [String] { var a: CFArray?; AXUIElementCopyActionNames(e, &a); return (a as? [String] ?? []).map { $0.hasPrefix("Name:") ? String($0.dropFirst(5).prefix { $0 != "\n" }) : $0 } }
    launch(); for t in ["Old", "Trip\n- [ ] passport\n- [x] tickets\n- bag", "Costs\n| Item | Cost |\n|---|---|\n| Tea | 3 |\n| Cake | 4 |"] { _ = send("add:" + t) }
    _ = send("clipimage"); _ = send("front"); _ = send("key:cmd+v"); _ = send("type:Photo"); s = send("key:esc"); wait(1.3)
    let me = AXUIElementCreateApplication(run.processIdentifier); func all() -> [(AXUIElement, String)] { (get(me, "AXWindows") as? [AXUIElement] ?? []).flatMap(tree) }
    var t = all(), text = t.map(\.1); func has(_ n: String, _ l: String) { check(n, text.contains(l), text.contains(l) ? "" : text.joined(separator: "\n   ")) }
    let named = text.filter { ["AXButton", "AXCheckBox", "AXTextField", "AXTextArea", "AXImage", "AXGroup", "AXList", "AXTable"].contains($0.components(separatedBy: "|")[0]) }
    check("everything has a name", !named.isEmpty && named.allSatisfy { !$0.components(separatedBy: "|")[1].isEmpty }, named.filter { $0.components(separatedBy: "|")[1].isEmpty })
    let order = text.filter { $0.hasPrefix("AXGroup|") }.map { $0.components(separatedBy: "|")[1] }; same("notes are read from top to bottom", order.filter { ["Photo", "Costs", "Trip"].contains($0) }, ["Photo", "Costs", "Trip"])
    has("the list", "AXList|Notes|"); has("a box and its state", "AXCheckBox|tickets|1"); has("  not ticked", "AXCheckBox|passport|0"); has("list signs are read as what you see", "AXTextArea|Note text|Trip\n☐     passport\n☑     tickets\n• bag"); has("an image", "AXImage|Image|")
    has("a table cell with its column", "AXCell|Cost|4"); has("  and the total", "AXCell|Cost|7"); has("  and the names", "AXCell|Column name 1|Item"); has("the strip", "AXButton|Collapse the pad|")
    let trip = t.first { $0.1.hasPrefix("AXGroup|Trip") }!.0; check("a note offers its actions", ["Pin to Top", "Move Up", "Pull Out", "Archive", "Delete"].allSatisfy(actions(trip).contains), actions(trip))
    let cell = t.first { $0.1 == "AXCell|Cost|4" }!.0; AXUIElementPerformAction(cell, "AXPress" as CFString); s = send("state"); same("pressing a cell puts the cursor in it", s.str("cell"), "2,1"); t = all(); text = t.map(\.1); has("  where you can write", "AXTextArea|Cost, row 2|4")
    let box = t.first { $0.1 == "AXCheckBox|passport|0" }!.0; AXUIElementPerformAction(box, "AXPress" as CFString); s = send("state"); same("pressing a box ticks it", s.checks, [true, true])
    let last = all().first { $0.1.hasPrefix("AXGroup|Old") }!.0; var raw: CFArray?; AXUIElementCopyActionNames(last, &raw)
    if let name = (raw as? [String])?.first(where: { $0.hasPrefix("Name:Archive") }) { AXUIElementPerformAction(last, name as CFString) }
    s = send("state"); check("the Archive action works", s.str("footer") == "Moved to the archive" && !s.rows.contains("Old"), s.str("footer"))
    _ = send("key:esc"); _ = send("front"); s = send("key:cmd+shift+a"); t = all(); text = t.map(\.1); check("an archived note", text.contains { $0.hasPrefix("AXGroup|Old|Archived") }, text); let old = t.first { $0.1.hasPrefix("AXGroup|Old") }?.0; check("  offers Restore and Delete", old.map { ["Restore", "Delete"].allSatisfy(actions($0).contains) } ?? false)
    s = send("key:cmd+comma"); t = all(); text = t.map(\.1); has("the theme in use", "AXButton|Plain|on"); _ = send("panelkey:esc"); _ = send("intro"); t = all(); text = t.map(\.1); check("the introduction can be read", text.contains { $0.contains("Press ⌃⌥N. The pad comes to the front") } && text.contains("AXCheckBox|Open at login|0"), text)
    s = send("collapse"); t = all(); text = t.map(\.1); check("the pill says what it is", text.contains { $0.hasPrefix("AXButton|Open the pad: ") }, text)

case "try": // selftest <app> try <keys to print> <command> <command> ...
    launch(); for c in CommandLine.arguments[4...] { s = send(c); print("[\(c)]", CommandLine.arguments[3].split(separator: ",").map { "\($0)=\(s[String($0)] ?? "")" }.joined(separator: " ").replacingOccurrences(of: "\n", with: "⏎")) }

default:
    launch(); let out = CommandLine.arguments[3]
    for t in ["Router settings are at `192.168.1.1`", "## Trip\nTrain at **14:00**, *window seat*. See [the site](https://example.com)\n- passport\n- charger\n1. book hotel\n2. ~~pack~~\n> Bring cash",
              "Deploy\n```sh\ngit push origin main\nssh admin@192.168.1.1 'systemctl restart everything --now --verbose'\n```", "Call the dentist after **14:00**. Ask about moving the March appointment.", "Before Thursday\n- [x] Passport photos\n- [ ] Reply to Mina about the lease, and ask whether the deposit is included\n- [ ] Order printer ink"] { _ = send("add:" + t) }
    _ = send("size:360,640"); _ = send("hover:Before Thursday"); _ = send("press:Pin to top"); _ = send("hover:Deploy"); _ = send("press:More"); _ = send("render:light,\(out)/open")
    _ = send("add:" + (1...30).map { "line \($0)" }.joined(separator: "\n")); _ = send("click:Trip"); _ = send("render:dark,\(out)/dark"); _ = send("key:esc")
    _ = send("hover:Call the dentist after 14:00. Ask about moving the March appointment."); _ = send("press:More"); _ = send("press:Archive"); _ = send("key:cmd+f"); _ = send("type:14:00"); _ = send("render:light,\(out)/search"); _ = send("key:esc,esc"); _ = send("front"); _ = send("render:light,\(out)/new"); _ = send("type:Book the ferry"); _ = send("key:return"); _ = send("type:Leaves at 9:40"); _ = send("render:dark,\(out)/writing"); _ = send("key:cmd+n"); _ = send("render:light,\(out)/next"); _ = send("key:esc")
    _ = send("key:cmd+n"); _ = send("clip:Trip costs\n| Item | Cost | Paid |\n|---|---|---|\n| Train to **Izmir** | €48.50 | yes |\n| Hotel, two nights with breakfast and a view of the sea | €132 | no |\n| Lunch | €56 | |"); _ = send("key:cmd+v"); _ = send("cell:1,1"); _ = send("render:light,\(out)/table"); _ = send("render:dark,\(out)/table-dark"); _ = send("key:esc"); _ = send("render:light,\(out)/table-rest"); _ = send("front"); _ = send("press:Table"); _ = send("render:light,\(out)/table-new")
    _ = send("key:esc"); _ = send("front"); _ = send("clip:Mon\tTue\tWed\tThu\tFri\tSat\tSun\nGym class\tCall Mina\tDentist\tGroceries\tCinema\tFerry\tNothing"); _ = send("key:cmd+v"); _ = send("render:dark,\(out)/table-wide"); _ = send("key:esc")
    _ = send("clipimage"); _ = send("key:cmd+n"); _ = send("key:cmd+v"); _ = send("type:A picture"); _ = send("hover:Before Thursday"); _ = send("press:Pull out"); _ = send("render:light,\(out)/pulled"); _ = send("press:Collapse this note"); _ = send("collapse"); _ = send("render:light,\(out)/pill")
}
print("  real mouse movements ignored:", send("state")["ignored"] ?? 0)
run.terminate(); gone()
UserDefaults.standard.removePersistentDomain(forName: suite)
try? FileManager.default.removeItem(at: URL(fileURLWithPath: NSHomeDirectory() + "/Library/Preferences/\(suite).plist"))
try? FileManager.default.removeItem(at: dir)
print(group, fails == 0 ? "ALL PASS" : "\(fails) FAILED", String(format: "%.0f s", Date().timeIntervalSince(t0)))
exit(fails == 0 ? 0 : 1)
