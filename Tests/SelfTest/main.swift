import AppKit
// Drives a debug build of the app through its test hook, with throwaway notes and settings.
// usage: selftest build/debug/DesktopPad.app focus|editing|notes|windows|saving|look [folder for pictures]
// Every group except "focus" keeps its windows invisible and never takes the keyboard.
let app = URL(fileURLWithPath: CommandLine.arguments[1]), group = CommandLine.arguments[2]
let dir = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-\(group)-\(getpid())")
try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
let suite = "local.desktoppad." + dir.lastPathComponent, hook = Notification.Name("local.desktoppad.test." + dir.lastPathComponent)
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
    c.environment = ["focus"].contains(group) ? ["PAD_DIR": dir.path] : ["PAD_DIR": dir.path, "PAD_QUIET": "1"]; run = nil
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
    s = send("key:cmd+z"); check("undo removes it", !s.rows[0].contains("images/"), s.rows[0].suffix(30))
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

case "notes":
    launch(); _ = send("front"); _ = send("type:first"); s = send("key:cmd+n"); same("Command-N finishes the note and starts a new one", [s.rows.joined(), s.str("draft"), s.str("focus")], ["first", "", "note"])
    s = send("type:second"); same("  the new one is on top", s.rows, ["second", "first"]); _ = send("hover:first"); _ = send("press:Pin to top"); _ = send("key:cmd+n"); s = send("type:third"); same("  above pinned notes while you write", s.rows, ["third", "first", "second"])
    s = send("click:second"); s = send("state"); same("leaving it puts it in its place", s.rows, ["first", "third", "second"]); same("  and a new empty one waits on top", s.str("draft"), ""); same("  while the cursor stays where you clicked", s.str("text"), "second")
    _ = send("key:esc"); same("only written notes are saved", db("select count(*) from notes"), "3"); _ = send("front"); _ = send("type:fourth"); crash(); launch(); s = send("state"); same("a half-written note survives a force quit", s.rows, ["first", "fourth", "third", "second"])
    s = send("front"); s = send("key:down"); same("Down goes from the new note to the first note", s.str("text"), "first"); s = send("key:up"); same("  and Up comes back", s.str("text"), ""); s = send("key:up"); same("  then on to search", s.str("focus"), "search"); s = send("type:zzz"); s = send("key:return"); same("Return in search adds nothing", [s.rows.count, s.str("query").count], [0, 3])
    _ = send("key:cmd+n"); s = send("state"); same("Command-N leaves search", [s.str("query"), s.str("focus"), "\(s.rows.count)"], ["", "note", "4"]); _ = send("key:esc")
    for t in ["first", "second", "third", "fourth"] { _ = send("hover:" + t); _ = send("press:More"); _ = send("press:Delete") }; wait(1.5)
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
    s = send("seed:5000"); wait(1); same("5,000 notes on disk", db("select count(*) from notes"), "5001"); run.terminate(); gone()
    var t = Date(); launch(); print("  start with 5,000 notes:", String(format: "%.2f s", Date().timeIntervalSince(t)))
    _ = send("key:cmd+f"); t = Date(); s = send("type:seed 49"); print("  typing 7 letters in search:", String(format: "%.2f s, of which 0.12 is the test's own wait", Date().timeIntervalSince(t)), s["count"] ?? "")
    check("  only a page of views exists", (s["views"] as? Int ?? 99) <= 30)
    let ps = Process(); ps.executableURL = URL(fileURLWithPath: "/bin/ps"); ps.arguments = ["-o", "rss=,%cpu=", "-p", "\(run.processIdentifier)"]; wait(2); try! ps.run(); ps.waitUntilExit()

case "try": // selftest <app> try <keys to print> <command> <command> ...
    launch(); for c in CommandLine.arguments[4...] { s = send(c); print("[\(c)]", CommandLine.arguments[3].split(separator: ",").map { "\($0)=\(s[String($0)] ?? "")" }.joined(separator: " ").replacingOccurrences(of: "\n", with: "⏎")) }

default:
    launch(); let out = CommandLine.arguments[3]
    for t in ["Router settings are at `192.168.1.1`", "## Trip\nTrain at **14:00**, *window seat*. See [the site](https://example.com)\n- passport\n- charger\n1. book hotel\n2. ~~pack~~\n> Bring cash",
              "Deploy\n```sh\ngit push origin main\nssh admin@192.168.1.1 'systemctl restart everything --now --verbose'\n```", "Call the dentist after **14:00**. Ask about moving the March appointment.", "Before Thursday\n- [x] Passport photos\n- [ ] Reply to Mina about the lease, and ask whether the deposit is included\n- [ ] Order printer ink"] { _ = send("add:" + t) }
    _ = send("size:360,640"); _ = send("hover:Before Thursday"); _ = send("press:Pin to top"); _ = send("hover:Deploy"); _ = send("press:More"); _ = send("render:light,\(out)/open")
    _ = send("add:" + (1...30).map { "line \($0)" }.joined(separator: "\n")); _ = send("click:Trip"); _ = send("render:dark,\(out)/dark"); _ = send("key:esc")
    _ = send("hover:Call the dentist after 14:00. Ask about moving the March appointment."); _ = send("press:More"); _ = send("press:Archive"); _ = send("key:cmd+f"); _ = send("type:14:00"); _ = send("render:light,\(out)/search"); _ = send("key:esc,esc"); _ = send("front"); _ = send("render:light,\(out)/new"); _ = send("type:Book the ferry"); _ = send("key:return"); _ = send("type:Leaves at 9:40"); _ = send("render:dark,\(out)/writing"); _ = send("key:cmd+n"); _ = send("render:light,\(out)/next"); _ = send("key:esc")
    _ = send("clipimage"); _ = send("key:cmd+n"); _ = send("key:cmd+v"); _ = send("type:A picture"); _ = send("hover:Before Thursday"); _ = send("press:Pull out"); _ = send("render:light,\(out)/pulled"); _ = send("press:Collapse this note"); _ = send("collapse"); _ = send("render:light,\(out)/pill")
}
run.terminate(); gone()
UserDefaults.standard.removePersistentDomain(forName: suite)
try? FileManager.default.removeItem(at: URL(fileURLWithPath: NSHomeDirectory() + "/Library/Preferences/\(suite).plist"))
try? FileManager.default.removeItem(at: dir)
print(group, fails == 0 ? "ALL PASS" : "\(fails) FAILED", String(format: "%.0f s", Date().timeIntervalSince(t0)))
exit(fails == 0 ? 0 : 1)
