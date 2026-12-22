#if DEBUG
import AppKit

/// Lets the self-test drive the app through its own event queue, without touching the user's mouse or keyboard.
/// Only in debug builds, and only when PAD_DIR points the app at a throwaway folder.
enum TestHook {
    private static var clock = 0.0, titles: [String] = [], popped: NSMenu?, stayed = false
    static func install(_ app: AppModel) {
        guard ProcessInfo.processInfo.environment["PAD_DIR"] != nil else { return }
        app.book.now = { Date().addingTimeInterval(clock) }
        let folder = app.store.folder
        Clipboard.board = NSPasteboard(name: .init("local.desktoppad." + folder.lastPathComponent)) // Tests run side by side.
        if PadPanel.isQuiet { AppModel.toastTime = (1.2, 1); CloudSync.times = (0.3, 1, 2, 300) }
        DistributedNotificationCenter.default().addObserver(forName: .init("local.desktoppad.test." + folder.lastPathComponent), object: nil, queue: .main) { note in
            let whole = note.object as? String ?? "", cut = whole.firstIndex(of: ":") ?? whole.endIndex
            let arg = cut < whole.endIndex ? String(whole[whole.index(after: cut)...]) : ""
            run(String(whole[..<cut]), arg, app)
            DispatchQueue.main.asyncAfter(deadline: .now() + (whole.hasPrefix("menu:") ? 0.8 : 0.12)) {
                try? JSONSerialization.data(withJSONObject: state(app), options: [.sortedKeys]).write(to: folder.appendingPathComponent("state.json"), options: .atomic)
            }
        }
    }

    private static func run(_ command: String, _ arg: String, _ app: AppModel) {
        let pad = app.pad!, windows = [pad.panel] + app.windows.values.map(\.panel) + (app.appearance.isOpen ? [app.appearance.panel] : []) + (app.shortcutPanel.isOpen ? [app.shortcutPanel.panel] : []) + (app.intro?.isOpen == true ? [app.intro!.panel] : [])
        switch command {
        case "toggle": pad.toggle()
        case "pick": // The same without showing the menu: "before,title" or "after,title" says when the pad loses the keyboard.
            guard let menu = delegate.status.menu else { return }
            let p = arg.split(separator: ",", maxSplits: 1).map(String.init), lose = { pad.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification)) }
            if p[0] == "before" { lose() }
            delegate.menuWillOpen(menu)
            if p[0] == "after" { lose() }
            titles = menu.items.filter { !$0.isHidden && !$0.isSeparatorItem }.map(\.title)
            delegate.menuDidClose(menu)
            if let i = menu.items.firstIndex(where: { $0.title == p.last && !$0.isHidden }) { menu.performActionForItem(at: i) }
        case "menu": // Opens the real menu in the menu bar and chooses the item with this title.
            guard let menu = delegate.status.menu else { return }
            let pick = Timer(timeInterval: 0.4, repeats: false) { _ in
                titles = menu.items.filter { !$0.isHidden && !$0.isSeparatorItem }.map(\.title)
                let i = menu.items.firstIndex { $0.title == arg && !$0.isHidden }
                menu.cancelTracking()
                if let i { DispatchQueue.main.async { menu.performActionForItem(at: i) } }
            }
            RunLoop.main.add(pick, forMode: .common)
            delegate.status.button?.performClick(nil)
        case "shortcut": // "show", "hide", or keys such as "45,ctrl,opt"
            let p = arg.components(separatedBy: ",")
            if arg == "show" { app.shortcutPanel.show() } else if arg == "hide" { app.shortcutPanel.hide() } else {
                var f = NSEvent.ModifierFlags(); for (n, m) in [("ctrl", NSEvent.ModifierFlags.control), ("opt", .option), ("shift", .shift), ("cmd", .command)] where p.contains(n) { f.insert(m) }
                let field = app.shortcutPanel.panel.contentView!.subviews.compactMap { $0 as? KeyField }.first!
                field.take(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: f, timestamp: 0, windowNumber: app.shortcutPanel.panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(p[0])!)!)
            }
        case "export": app.export(into: URL(fileURLWithPath: arg))
        case "intro": app.showIntro()
        case "do": // Runs what the menu under Command-K offers, by its title.
            let w = active(app), surface = app.windows.values.first { $0.panel === w } as Surface? ?? pad
            let all = app.commands(in: surface).flatMap { $0 }.flatMap { [$0] + $0.children }
            if let c = all.first(where: { $0.title == arg }) { c.run() } else { NSLog("no command: %@", arg) }
        case "panelkey": // Keys for the Appearance or the shortcut window.
            let w = app.shortcutPanel.isOpen ? app.shortcutPanel.panel : app.appearance.panel
            arg.split(separator: ",").forEach { key(String($0), w) }
        case "openmenu": // The real menu under Command-K. It is closed again after a moment.
            RunLoop.main.add(Timer(timeInterval: 0.4, repeats: false) { _ in stayed = pad.place == .front; popped?.cancelTracking() }, forMode: .common)
            let seen = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { popped = $0.object as? NSMenu; titles = popped?.items.map(\.title) ?? [] }
            _ = app.perform(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40)!, in: pad)
            NotificationCenter.default.removeObserver(seen)
        case "sync": app.syncs = arg == "on"

        case "front": pad.setCollapsed(false); pad.bringForward(focus: true)
        case "collapse": pad.setCollapsed(!pad.isCollapsed)
        case "type": // As the input system delivers it, one character at a time.
            for c in arg { (active(app).firstResponder as? NSTextView)?.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) }
        case "key": arg.split(separator: ",").forEach { key(String($0), active(app)) }
        case "clip":
            Clipboard.board.clearContents()
            Clipboard.board.setString(arg, forType: .string)
        case "clipsheet": // Cells as a spreadsheet copies them.
            Clipboard.board.clearContents()
            Clipboard.board.setString(arg, forType: .string)
            Clipboard.board.setString("<html><body><table><tr><td>x</td></tr></table></body></html>", forType: .html)
        case "look": // "theme=Rose", "paper=#aabbcc", "font=Georgia" or "clear=1"
            let p = arg.components(separatedBy: "="); var theme = Look.theme
            switch p[0] { case "theme": theme = Theme.all.first { $0.name == p[1] }!; case "paper": theme.paper = p[1]; case "font": theme.font = p[1]; default: theme.clear = Double(p[1])! }
            app.setLook(theme, coloursNotes: Look.coloursNotes)
        case "cell": // "row,column" clicks a cell of the first table.
            let n = arg.split(separator: ",").compactMap { Int($0) }
            if let t = table(app), let w = t.window {
                let r = t.frame(of: .init(row: n[0], column: n[1])), p = NSPoint(x: r.maxX - 3, y: r.midY)
                guard let hit = w.contentView!.hitTest(w.contentView!.superview!.convert(t.convert(p, to: nil), from: nil)), hit.isDescendant(of: t) else { return NSLog("covered cell") }
                mouse(.leftMouseDown, t.convert(p, to: nil), w); mouse(.leftMouseUp, t.convert(p, to: nil), w)
            }
        case "summary": if let t = table(app), let kind = Table.Summary(rawValue: arg) { t.setSummary(kind) }
        case "overtable": if let t = table(app) { t.mouseEntered(with: NSEvent()) }
        case "clipimage":
            let image = NSImage(size: NSSize(width: 320, height: 120), flipped: false) { NSColor.systemTeal.setFill(); $0.fill(); return true }
            Clipboard.board.clearContents()
            Clipboard.board.setData(image.tiffRepresentation!, forType: .tiff)
        case "press": // A real click on the control with this name.
            for w in windows { if let v = find(arg, w.contentView!), w.isVisible { return click(v, w) } }
        case "hover":
            for w in windows { if let v = note(arg, w.contentView!) { (v.superview as? PadList)?.hover(NSPoint(x: v.frame.midX, y: v.frame.minY + 20)) } }
        case "click":
            for w in windows { if let v = note(arg, w.contentView!) { return click(v, w) } }
        case "grip": // "title,dy" drags a note by its dots.
            let p = arg.split(separator: ","), dy = Double(p[1])!
            guard let v = note(String(p[0]), pad.panel.contentView!), let list = v.superview as? PadList else { return }
            list.hover(NSPoint(x: v.frame.midX, y: v.frame.minY + 20))
            if let g = find("Drag to move", pad.panel.contentView!) {
                let a = g.convert(NSPoint(x: g.bounds.midX, y: g.bounds.midY), to: nil)
                mouse(.leftMouseDown, a, pad.panel)
                for i in 1...5 { mouse(.leftMouseDragged, NSPoint(x: a.x, y: a.y - dy * Double(i) / 5), pad.panel) }
                mouse(.leftMouseUp, NSPoint(x: a.x, y: a.y - dy), pad.panel)
            }
        case "size": let n = arg.split(separator: ",").compactMap { Double($0) }; pad.panel.setContentSize(NSSize(width: n[0], height: n[1]))
        case "move": let n = arg.split(separator: ",").compactMap { Double($0) }; pad.panel.setFrameOrigin(NSPoint(x: n[0], y: n[1]))
        case "screens": NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        case "days": clock += Double(arg)! * 86_400; app.tidy()
        case "seed": for i in 0..<Int(arg)! { let n = app.book.add("Seed \(i)\n- [ ] item\nSome **ordinary** words about errands"); if i % 50 != 0 { app.book.archive(n.id) } }; app.refresh()
        case "add": app.book.add(arg); app.refresh()
        case "render":
            let n = arg.split(separator: ",", maxSplits: 1).map(String.init)
            for (i, w) in windows.enumerated() {
                // Paper with a fixed colour looks the same in light and dark mode.
                if (w.contentView as? SheetView).map({ Look.theme.paper == nil && $0.tint == nil }) ?? true { w.appearance = NSAppearance(named: n[0] == "dark" ? .darkAqua : .aqua) }
                let v = w.contentView!; v.layoutSubtreeIfNeeded()
                guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: n[1] + (i == 0 ? "" : "-\(i)") + ".png"))
            }
        default: break
        }
    }

    private static func mouse(_ type: NSEvent.EventType, _ at: NSPoint, _ w: NSWindow) {
        NSApp.postEvent(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
    }
    private static func click(_ v: NSView, _ w: NSWindow) {
        if PadPanel.isQuiet, let b = v as? NSButton {
            // Would a click in the middle reach this button? Then press it.
            let r = b.bounds, hit = w.contentView!.hitTest(w.contentView!.superview!.convert(b.convert(NSPoint(x: r.midX, y: r.midY), to: nil), from: nil))
            if hit === b { (w as! PadPanel).onMouseDown?(); b.performClick(nil) } else { NSLog("covered: %@ by %@", b.accessibilityLabel() ?? "", String(describing: hit)) }
            return
        }
        let r = v.bounds.intersection(v.visibleRect), p = v.convert(NSPoint(x: r.midX, y: v is NoteView ? (v.isFlipped ? r.minY + 22 : r.maxY - 22) : r.midY), to: nil)
        mouse(.leftMouseDown, p, w); mouse(.leftMouseUp, p, w)
    }
    /// The window being typed in. Quiet tests have no key window.
    private static func active(_ app: AppModel) -> NSWindow {
        let all = [app.pad.panel] + app.windows.values.map(\.panel)
        return all.first { $0.isKeyWindow } ?? all.last { $0.firstResponder is PadTextView } ?? app.pad.panel
    }
    private static func key(_ name: String, _ w: NSWindow) {
        var flags: NSEvent.ModifierFlags = [], base = name
        for (word, flag) in [("cmd+", NSEvent.ModifierFlags.command), ("shift+", .shift), ("opt+", .option), ("ctrl+", .control)] where base.contains(word) { flags.insert(flag); base = base.replacingOccurrences(of: word, with: "") }
        let codes: [String: (String, UInt16)] = ["return": ("\r", 36), "tab": ("\t", 48), "delete": ("\u{7f}", 51), "esc": ("\u{1b}", 53), "fdelete": ("\u{F728}", 117), "up": ("\u{F700}", 126), "down": ("\u{F701}", 125),
                                               "left": ("\u{F702}", 123), "right": ("\u{F703}", 124), "a": ("a", 0), "b": ("b", 11), "i": ("i", 34), "z": ("z", 6), "v": ("v", 9), "n": ("n", 45), "f": ("f", 3), "k": ("k", 40), "p": ("p", 35), "o": ("o", 31), "m": ("m", 46), "w": ("w", 13), "l": ("l", 37), "t": ("t", 17), "comma": (",", 43), "tick": ("`", 50), "space": (" ", 49)]
        guard let (text, code) = codes[base] else { return }
        if ["up", "down", "left", "right", "fdelete"].contains(base) { flags.formUnion([.function, .numericPad]) }
        let chars = !flags.contains(.shift) ? text : base == "tab" ? "\u{19}" : text.uppercased()
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
        if w.isKeyWindow { return NSApp.postEvent(event, atStart: false) }
        if flags.contains(.command), (w as? PadPanel)?.onCommand?(event) == true { return }
        guard flags.contains(.command), base != "return" else { return w.sendEvent(event) }
        let wanted = flags.contains(.shift) ? base.uppercased() : base
        guard let item = NSApp.mainMenu?.items.first?.submenu?.items.first(where: { $0.keyEquivalent == wanted }), let action = item.action else { return }
        if let target = item.target { _ = target.perform(action, with: nil) } else { w.firstResponder?.tryToPerform(action, with: nil) }
    }

    private static func all(_ v: NSView) -> [NSView] { v.isHidden ? [] : [v] + v.subviews.flatMap(all) }
    private static func find(_ name: String, _ root: NSView) -> NSView? {
        all(root).first { ($0 is NSButton || $0 is StripView || $0 is GripView || $0 is SearchField) && ($0.accessibilityLabel() == name || $0 is StripView && $0.accessibilityLabel()?.hasPrefix(name + ":") == true || ($0 as? WordButton)?.title == name) }
    }
    /// The table with the cursor, or the topmost one.
    private static func table(_ app: AppModel) -> TablePart? {
        let found = (app.windows.values.map(\.panel) + [app.pad.panel]).flatMap { all($0.contentView!).compactMap { $0 as? TablePart } }
        return found.first { $0.cell != nil } ?? found.max { $0.convert($0.bounds, to: nil).maxY < $1.convert($1.bounds, to: nil).maxY }
    }
    private static func note(_ title: String, _ root: NSView) -> NoteView? { all(root).compactMap { $0 as? NoteView }.first { $0.accessibilityLabel()?.hasPrefix(title) == true } }

    private static func state(_ app: AppModel) -> [String: Any] {
        let pad = app.pad!, p = pad.panel, f = p.frame, views = all(p.contentView!)
        let first = active(app).firstResponder as? NSTextView
        let draft = app.book[app.book.draft]!
        // An empty new note is always there, so it is reported apart from the others.
        let list: [String] = pad.list.rows.filter { $0.id != draft.id || !draft.isBlank }.map { row in
            let n = app.book[row.id]!
            switch row { case .note: return n.body; case .archived: return "ARCHIVED " + n.body; case .pulledOut: return "OUT " + n.body }
        }
        let grid = table(app), html = Clipboard.board.data(forType: .html).flatMap { NSAttributedString(html: $0, documentAttributes: nil) }
        let surface = app.windows.values.first { $0.panel === active(app) } as Surface? ?? pad, other = app.shortcutPanel.isOpen ? app.shortcutPanel.panel : app.appearance.panel
        var focus = ""
        if first is SearchEditor { focus = "search" } else if let text = first as? PadTextView { focus = "\(text.mode)" } else if let row = p.firstResponder as? QuietRow { focus = "row " + (row.accessibilityLabel() ?? "") }
        let more: [String: Any] = ["voice": Voice.last, "stayed": stayed, "commands": app.commands(in: surface).flatMap { $0 }.map(\.title), "intro": app.intro?.isOpen == true ? app.intro!.text : [], "panelFocus": (other.firstResponder as? NSView)?.accessibilityLabel() ?? ""]
        let main: [String: Any] = ["shortcut": app.shortcutPanel.text + [app.pad.hotKey.shortcut?.text ?? "none", "\(app.pad.hotKey.isRegistered)", "\(app.shortcutPanel.isOpen)"], "ignored": PadPanel.ignored, "sync": app.sync.status.text, "menu": titles, "cell": grid?.cell.map { "\($0.row),\($0.column)" } ?? "", "tableFrame": grid.map { [$0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height] } ?? [], "tableWidth": grid?.gridWidth ?? 0,
                "totals": grid?.shownTotals ?? [], "editor": grid?.text.map { [$0.frame.height, $0.isHidden ? 0 : 1] } ?? [], "html": html?.string ?? "",
                "look": "\(Look.theme.name) \(Look.theme.paper ?? "auto") \(Look.theme.font) \(Look.theme.spacing) \(Look.theme.style) \(Look.theme.clear) \(Look.coloursNotes)", "panel": app.appearance.isOpen, "beside": app.appearance.isOpen ? !app.appearance.panel.frame.intersects(f) : true,
                "colours": pad.list.noteViews.map { $0.tint?.rawValue ?? "" }, "place": pad.place == .front ? "front" : "desktop", "level": p.level.rawValue, "key": p.isKeyWindow, "visible": p.isVisible,
                "collapsed": pad.isCollapsed, "frame": [f.minX, f.minY, f.width, f.height], "hotKey": pad.hotKey.isRegistered, "window": p.windowNumber,
                "screen": p.screen?.localizedName ?? "", "rows": Array(list.prefix(60)), "count": list.count, "draft": pad.list.rows.first?.id == draft.id ? draft.body : "none", "scroll": pad.list.scroll.contentView.bounds.minY, "query": pad.query,
                "focus": focus, "text": first?.string ?? "",
                "sel": [first?.selectedRange().location ?? -1, first?.selectedRange().length ?? 0], "footer": (views.compactMap { $0 as? FooterView }.first?.text) ?? "",
                "pill": (views.compactMap { $0 as? StripView }.first?.pillText) ?? "",
                "buttons": views.compactMap { $0 is NSButton || $0 is GripView ? $0.accessibilityLabel() ?? "" : nil }, "checks": views.compactMap { ($0 as? CheckBox).map { $0.state == .on } },
                "clip": Clipboard.board.string(forType: .string) ?? "", "views": pad.list.noteViews.count, "heights": pad.list.noteViews.prefix(20).map { $0.frame.height },
                "windows": app.windows.values.map { ["title": app.book[$0.id]?.title ?? "", "collapsed": $0.isCollapsed, "key": $0.panel.isKeyWindow, "level": $0.panel.level.rawValue, "onScreen": $0.panel.isVisible,
                                                     "frame": [$0.panel.frame.minX, $0.panel.frame.minY, $0.panel.frame.width, $0.panel.frame.height], "pill": $0.strip.pillText] as [String: Any] }]
        return more.merging(main) { a, _ in a }
    }
}
#endif
