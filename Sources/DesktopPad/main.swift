import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var app: AppModel!
    var status: NSStatusItem!
    private let archiveMenu = NSMenu()
    private var syncItem: NSMenuItem!, syncStatus: NSMenuItem!, syncFolder: NSMenuItem!
    private var padItem: NSMenuItem!, hideItem: NSMenuItem!, loginItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        PadPanel.isQuiet = ProcessInfo.processInfo.environment["PAD_QUIET"] != nil
        #endif
        let test = ProcessInfo.processInfo.environment["PAD_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        if test == nil, let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0 != .current }) {
            exit(0) // Two copies must not write to the same notes.
        }
        NSApp.mainMenu = makeMainMenu()
        let defaults = test.flatMap { UserDefaults(suiteName: "local.desktoppad." + $0.lastPathComponent) } ?? .standard
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 450])
        do {
            app = try AppModel(folder: test ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DesktopPad", isDirectory: true), defaults: defaults,
                               shared: test == nil ? SyncFolder(root: SyncFolder.iCloudDrive.appendingPathComponent("Desktop Pad", isDirectory: true), isCloud: true)
                                   // Tests never touch the real iCloud Drive.
                                   : SyncFolder(root: ProcessInfo.processInfo.environment["PAD_SYNC"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? test!.appendingPathComponent("shared", isDirectory: true), isCloud: false),
                               mac: test.flatMap { _ in ProcessInfo.processInfo.environment["PAD_MAC"] } ?? CloudSync.thisMac)
        } catch {
            let alert = NSAlert()
            alert.messageText = "The notes could not be opened"
            if case DiskStore.Problem.newerVersion = error { alert.informativeText = "They were saved by a newer version of this app. Nothing was changed." } else { alert.informativeText = "Nothing was changed. \(error.localizedDescription)" }
            alert.runModal()
            exit(1)
        }
        makeStatusItem()
        if test == nil || ProcessInfo.processInfo.environment["PAD_INTRO"] != nil { app.introduce() }
        // Opening the app from Finder makes it active; give that back straight away.
        DispatchQueue.main.async { if NSApp.isActive { NSApp.deactivate() } }
        #if DEBUG
        TestHook.install(app)
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) { app?.quit() }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @objc func bringPad() { app.pad.setCollapsed(false); app.pad.bringForward(focus: true) }
    @objc func sendPadBack() { app.pad.sendToDesktop() }
    @objc func hidePad() { app.pad.hide() }
    @objc func newNote() { app.pad.setCollapsed(false); app.pad.bringForward(focus: false); app.pad.newNote() }
    @objc func find() { app.pad.setCollapsed(false); app.pad.bringForward(focus: false); app.pad.focusSearch() }
    @objc func showAppearance() { app.pad.setCollapsed(false); app.pad.bringForward(focus: false); app.appearance.show() }
    @objc func toggleSync() { app.syncs.toggle() }
    @objc func toggleLogin() { Login.isOn.toggle() }
    @objc func showIntro() { app.showIntro() }
    @objc func showSyncFolder() { NSWorkspace.shared.open(app.sync.folder.root) }
    @objc func showShortcut() { app.shortcutPanel.show() }
    @objc func export() { app.chooseExport() }
    @objc func resetPlace() { app.pad.resetPlace() }
    @objc func setArchiveDays(_ sender: NSMenuItem) { app.archiveDays = sender.tag }

    private func makeStatusItem() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "note.text", accessibilityDescription: "Pad")
        let menu = NSMenu()
        menu.delegate = self
        padItem = item("Bring Pad to Front", #selector(bringPad))
        hideItem = item("Hide Pad", #selector(hidePad))
        menu.addItem(padItem); menu.addItem(hideItem)
        menu.addItem(item("New Note", #selector(newNote)))
        menu.addItem(item("Appearance…", #selector(showAppearance)))
        menu.addItem(item("Shortcut…", #selector(showShortcut)))
        menu.addItem(.separator())
        let archive = NSMenuItem(title: "Archive Untouched Notes", action: nil, keyEquivalent: "")
        for (title, days) in [("After 7 Days", 7), ("After 14 Days", 14), ("After 30 Days", 30), ("Never", 0)] {
            let i = item(title, #selector(setArchiveDays(_:))); i.tag = days
            archiveMenu.addItem(i)
        }
        archiveMenu.delegate = self
        archive.submenu = archiveMenu
        menu.addItem(archive)
        menu.addItem(item("Export All Notes…", #selector(export)))
        syncItem = item("Sync with iCloud Drive", #selector(toggleSync))
        syncStatus = NSMenuItem(title: "", action: nil, keyEquivalent: ""); syncStatus.indentationLevel = 1
        syncFolder = item("Show Synced Notes in Finder", #selector(showSyncFolder)); syncFolder.indentationLevel = 1
        [syncItem, syncStatus, syncFolder].forEach(menu.addItem)
        loginItem = item("Open at Login", #selector(toggleLogin))
        menu.addItem(loginItem)
        menu.addItem(item("Reset Position", #selector(resetPlace)))
        menu.addItem(item("Show Introduction", #selector(showIntro)))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit DesktopPad", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
        status.menu = menu
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === archiveMenu { for i in menu.items { i.state = i.tag == app.archiveDays ? .on : .off } }
    }
    func menuWillOpen(_ menu: NSMenu) {
        guard menu === status.menu else { return }
        app.pad.menuOpened()
        // Each item says what it will do now.
        let isFront = app.pad.place == .front && !app.pad.isCollapsed, isVisible = app.pad.panel.isVisible
        padItem.title = !isVisible ? "Show Pad" : isFront ? "Send Pad to Desktop" : "Bring Pad to Front"
        padItem.action = isFront && isVisible ? #selector(sendPadBack) : #selector(bringPad)
        hideItem.isHidden = !isVisible
        let keys = app.pad.hotKey.shortcut
        padItem.keyEquivalent = keys?.menuKey ?? ""; padItem.keyEquivalentModifierMask = keys?.flags ?? []
        loginItem.state = Login.isOn ? .on : .off
        syncItem.state = app.syncs ? .on : .off
        syncStatus.isHidden = !app.syncs; syncFolder.isHidden = !app.syncs
        syncStatus.title = app.sync.status.text
        if app.syncs { app.sync.look() }
    }
    func menuDidClose(_ menu: NSMenu) { if menu === status.menu { app.pad.menuClosed() } }

    private func item(_ title: String, _ action: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.target = self
        return item
    }

    /// Never visible, but it is what makes the keyboard shortcuts work in the pad.
    private func makeMainMenu() -> NSMenu {
        let main = NSMenu(), holder = NSMenuItem(), edit = NSMenu(title: "Edit")
        for (title, action, key) in [("Undo", #selector(PadTextView.undo(_:)), "z"), ("Redo", #selector(PadTextView.redo(_:)), "Z"), ("Cut", #selector(NSText.cut(_:)), "x"),
                                     ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a"),
                                     ("Bold", #selector(PadTextView.toggleBold(_:)), "b"), ("Italic", #selector(PadTextView.toggleItalic(_:)), "i")] {
            edit.addItem(NSMenuItem(title: title, action: action, keyEquivalent: key))
        }
        edit.addItem(item("New Note", #selector(newNote), "n"))
        edit.addItem(item("Find", #selector(find), "f"))
        holder.submenu = edit
        main.addItem(holder)
        return main
    }
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
