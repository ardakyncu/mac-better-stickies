import AppKit

/// One thing you can do, for the menu under ⌘K, its own shortcut and VoiceOver.
struct Command {
    var title: String, key = "", flags = NSEvent.ModifierFlags.command, isOn = false
    var children: [Command] = []
    /// Offered by VoiceOver on the note itself.
    var isSpoken = false
    var run: () -> Void = {}
}

/// What VoiceOver says by itself.
enum Voice {
    private(set) static var last = ""
    static var isOn: Bool { NSWorkspace.shared.isVoiceOverEnabled }
    static func say(_ text: String, from element: Any? = nil) {
        last = text
        guard let element = element ?? NSApp.keyWindow else { return }
        NSAccessibility.post(element: element, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

extension NSEvent {
    private static let used: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
    func matches(_ c: Command) -> Bool {
        guard !c.key.isEmpty, modifierFlags.intersection(Self.used) == c.flags else { return false }
        // The second one gives a Latin letter on keyboards for other alphabets.
        return charactersIgnoringModifiers?.lowercased() == c.key || characters(byApplyingModifiers: .command)?.lowercased() == c.key
    }
}

extension AppModel {
    private static let up = "\u{f700}", down = "\u{f701}", backspace = "\u{7f}"

    /// Everything that can be done where the cursor is now.
    func commands(in surface: Surface) -> [[Command]] {
        guard let list = surface.notes else { return [] }
        let general = surface === pad ? padCommands() : windowCommands(surface as! NoteWindow)
        guard let id = list.focusedNote, let view = list.noteView(id) else { return general }
        return noteCommands(view, list) + [[Command(title: surface === pad ? "Pad" : "Window", children: general.flatMap { $0 })]]
    }

    func noteCommands(_ view: NoteView, _ list: PadList) -> [[Command]] {
        let id = view.id
        guard let note = book[id] else { return [] }
        var add = [Command(title: "Checklist", key: "l", flags: [.command, .shift]) { view.addChecklist() }, Command(title: "Table", key: "t", flags: [.command, .option]) { view.addTable() }, Command(title: "Code") { view.addCode() }]
        if id == book.draft, note.isBlank { return [add] }
        add.append(Command(title: "Edit as Markdown", isOn: view.isSource) { view.toggleSource() })
        var place = [Command(title: note.pinned ? "Unpin" : "Pin to Top", key: "p", isSpoken: true) { [unowned self] in self.pin(id); Voice.say(note.pinned ? "Unpinned" : "Pinned to the top") }]
        if list.isWindow { place = [Command(title: "Return to the Pad", key: "w", isSpoken: true) { [unowned self] in self.returnToPad(id) }] } else {
            if list.canMove(id, up: true) { place.append(Command(title: "Move Up", key: Self.up, flags: [.command, .control], isSpoken: true) { list.move(id, up: true) }) }
            if list.canMove(id, up: false) { place.append(Command(title: "Move Down", key: Self.down, flags: [.command, .control], isSpoken: true) { list.move(id, up: false) }) }
            place.append(Command(title: "Pull Out", key: "o", isSpoken: true) { [unowned self] in self.pullOut(id); self.reveal(id) })
        }
        if Look.coloursNotes {
            place.append(Command(title: "Colour", children: [Command(title: "Paper Colour", isOn: note.colour == nil) { [unowned self] in self.setColour(id, nil) }] + NoteColour.allCases.map { c in Command(title: c.name, isOn: note.colour == c) { [unowned self] in self.setColour(id, c) } }))
        }
        var here: [Command] = []
        if let done = view.tickAtCursor { here.append(Command(title: done ? "Untick" : "Tick", key: "\r") { view.tick() }) }
        if let table = view.focusedTable { here.append(Command(title: "This Table", children: table.commands)) }
        for (i, image) in view.images.enumerated() { here.append(Command(title: view.images.count == 1 ? "Remove Image" : "Remove Image \(i + 1)") { image.remove() }) }
        let end = [Command(title: "Archive", key: "a", flags: [.command, .control], isSpoken: true) { [unowned self] in list.after(id) { self.archive(id) } },
                   Command(title: "Delete", key: Self.backspace, flags: [.command, .shift], isSpoken: true) { [unowned self] in list.after(id) { self.delete(id) } }]
        return [here, place, add, end].filter { !$0.isEmpty }
    }

    private func padCommands() -> [[Command]] {
        var all = [Command(title: "New Note", key: "n") { [unowned self] in self.pad.newNote() }, Command(title: "Find", key: "f") { [unowned self] in self.pad.focusSearch() },
                   Command(title: pad.showsArchive ? "Back to Notes" : "Archived Notes", key: "a", flags: [.command, .shift]) { [unowned self] in self.pad.openArchive() },
                   Command(title: "Appearance…", key: ",") { [unowned self] in self.appearance.show(); self.appearance.takeKeyboard() }]
        if !windows.isEmpty { all.append(Command(title: "Next Window", key: "`") { [unowned self] in self.nextWindow() }) }
        all += [Command(title: pad.isCollapsed ? "Open" : "Collapse", key: "m") { [unowned self] in self.pad.setCollapsed(!self.pad.isCollapsed) }, Command(title: "Send to Desktop", key: "w") { [unowned self] in self.pad.sendToDesktop() }]
        return [all]
    }
    private func windowCommands(_ window: NoteWindow) -> [[Command]] {
        [[Command(title: "Next Window", key: "`") { [unowned self] in self.nextWindow() }, Command(title: window.isCollapsed ? "Open" : "Collapse", key: "m") { window.setCollapsed(!window.isCollapsed) }],
         [Command(title: "Return to the Pad", key: "w") { [unowned self] in self.returnToPad(window.id) }]]
    }

    // MARK: Running them

    /// A shortcut such as ⌘P. ⌘K shows the menu with all of them.
    func perform(_ event: NSEvent, in surface: Surface) -> Bool {
        let all = commands(in: surface)
        if event.matches(Command(title: "", key: "k")) { showCommands(all, in: surface); return true }
        guard let hit = all.flatMap({ $0 }).flatMap({ [$0] + $0.children }).first(where: { event.matches($0) }) else { return false }
        if !event.isARepeat || [Self.up, Self.down].contains(hit.key) { hit.run() }
        return true
    }

    private func showCommands(_ groups: [[Command]], in surface: Surface) {
        guard !PadPanel.isQuiet else { return }
        let menu = CommandMenu.make(groups), content = surface.panel.contentView!
        var at = NSPoint(x: 24, y: StripView.openHeight + 40)
        if let list = surface.notes, let view = list.focusedNote.flatMap({ list.noteView($0) }) {
            let r = view.convert(view.visibleRect, to: content)
            at = NSPoint(x: r.minX + 24, y: min(r.minY + 30, r.maxY))
        }
        menu.popUp(positioning: nil, at: at, in: content)
    }

    /// Goes round the pad and the notes in their own windows.
    func nextWindow() {
        let all = [pad as Surface] + windows.values.sorted { ($0.panel.frame.maxY, $0.id) > ($1.panel.frame.maxY, $1.id) }
        let now = all.firstIndex { $0.panel.isKeyWindow } ?? all.lastIndex { $0.notes?.focusedNote != nil } ?? 0, next = all[(now + 1) % all.count]
        if let window = next as? NoteWindow { window.reveal(); Voice.say(window.pill.title, from: window.panel) } else { all[now].panel.makeFirstResponder(nil); pad.setCollapsed(false); pad.bringForward(focus: true) }
    }
}

final class CommandMenu: NSMenu {
    private final class Item: NSMenuItem {
        var command: Command?
        @objc func go() { command?.run() }
    }
    static func make(_ groups: [[Command]]) -> NSMenu {
        let menu = CommandMenu()
        menu.autoenablesItems = false
        for (i, group) in groups.enumerated() {
            if i > 0 { menu.addItem(.separator()) }
            for c in group {
                let item = Item(title: c.title, action: #selector(Item.go), keyEquivalent: c.key)
                item.keyEquivalentModifierMask = c.flags; item.command = c; item.target = item; item.state = c.isOn ? .on : .off
                if !c.children.isEmpty { item.action = nil; item.submenu = make([c.children]) }
                menu.addItem(item)
            }
        }
        return menu
    }
}
