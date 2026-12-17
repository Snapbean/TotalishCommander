import AppKit
import TotalishCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var windowController: MainWindowController?

    /// Stored appearance choice; anything else (or nothing) means "follow the system".
    private static let appearanceKey = "appearance"
    private static let appearances: [(title: String, value: String, name: NSAppearance.Name?)] = [
        ("System", "system", nil), ("Light", "light", .aqua), ("Dark", "dark", .darkAqua),
    ]

    func applicationDidFinishLaunching(_ notification: Notification) {
        applyAppearance()
        NSApp.mainMenu = buildMenu()
        let wc = MainWindowController()
        wc.showWindow(nil)
        windowController = wc
        NSApp.activate()
        DispatchQueue.main.async {
            guard let window = wc.window else { return wc.start() }
            FullDiskAccess.askAtLaunch(over: window) { wc.start() }
        }
    }

    @MainActor @objc func showFullDiskAccess(_ sender: Any?) { FullDiskAccess.showStatus() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        windowController?.flushHistory() // visited folders are written in the background
    }

    private var appearanceChoice: String {
        UserDefaults.standard.string(forKey: Self.appearanceKey) ?? "system"
    }

    private func applyAppearance() {
        let name = Self.appearances.first { $0.value == appearanceChoice }?.name
        NSApp.appearance = name.flatMap(NSAppearance.init(named:))
    }

    @objc func chooseAppearance(_ sender: NSMenuItem) {
        UserDefaults.standard.set(sender.representedObject as? String, forKey: Self.appearanceKey)
        applyAppearance()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(chooseAppearance(_:)) {
            menuItem.state = menuItem.representedObject as? String == appearanceChoice ? .on : .off
        }
        return true
    }

    func buildMenu() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu()
        // The standard panel: name, icon, and the version and build number from Info.plist.
        appMenu.addItem(withTitle: "About TotalishCommander",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Full Disk Access…", action: #selector(showFullDiskAccess(_:)), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide TotalishCommander", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit TotalishCommander", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(submenu: appMenu, title: "TotalishCommander")

        // All file commands go through the responder chain to MainWindowController.
        let files = NSMenu(title: "Files")
        files.addItem(item("Quick Look", #selector(MainWindowController.toggleQuickLook(_:)), fkey: NSF3FunctionKey))
        files.addItem(item("Edit", #selector(MainWindowController.editFile(_:)), fkey: NSF4FunctionKey))
        files.addItem(item("Copy…", #selector(MainWindowController.copyFiles(_:)), fkey: NSF5FunctionKey))
        files.addItem(item("Pack…", #selector(MainWindowController.packFiles(_:)), fkey: NSF5FunctionKey, modifiers: .option))
        files.addItem(item("Move…", #selector(MainWindowController.moveFiles(_:)), fkey: NSF6FunctionKey))
        files.addItem(item("Rename…", #selector(MainWindowController.renameFile(_:)), fkey: NSF6FunctionKey, modifiers: .shift))
        files.addItem(withTitle: "Multi-Rename…", action: #selector(MainWindowController.multiRename(_:)), keyEquivalent: "m")
            .keyEquivalentModifierMask = .control
        files.addItem(item("New Folder…", #selector(MainWindowController.makeDirectory(_:)), fkey: NSF7FunctionKey))
        files.addItem(item("Move to Trash…", #selector(MainWindowController.deleteFiles(_:)), fkey: NSF8FunctionKey))
        files.addItem(.separator())
        // Retitled "Resume Transfer" by menu validation when nothing runs and a transfer is paused.
        files.addItem(withTitle: "Pause Transfer", action: #selector(MainWindowController.pauseOrResumeTransfer(_:)), keyEquivalent: "p")
        files.addItem(withTitle: "Cancel Transfer", action: #selector(MainWindowController.cancelTransfer(_:)), keyEquivalent: ".")
        main.addItem(submenu: files, title: "Files")

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo Multi-Rename", action: #selector(MainWindowController.undoMultiRename(_:)), keyEquivalent: "z")
        edit.addItem(.separator())
        // Standard items keep text editing working in dialogs; in a panel, Select All marks all files.
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Deselect All", action: #selector(MainWindowController.unmarkAll(_:)), keyEquivalent: "A")
        edit.addItem(withTitle: "Select by Pattern…", action: #selector(MainWindowController.markByPattern(_:)), keyEquivalent: "s")
        edit.addItem(withTitle: "Deselect by Pattern…", action: #selector(MainWindowController.unmarkByPattern(_:)), keyEquivalent: "D")
        edit.addItem(withTitle: "Invert Selection", action: #selector(MainWindowController.invertMarks(_:)), keyEquivalent: "i")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Quick Filter", action: #selector(MainWindowController.quickFilter(_:)), keyEquivalent: "f")
        edit.addItem(withTitle: "Clear Filter", action: #selector(MainWindowController.clearFilter(_:)), keyEquivalent: "") // Esc
        main.addItem(submenu: edit, title: "Edit")

        let view = NSMenu(title: "View")
        // Choosing the active sort again reverses it.
        view.addItem(withTitle: "Sort by Name", action: #selector(MainWindowController.sortByName(_:)), keyEquivalent: "1")
        view.addItem(withTitle: "Sort by Extension", action: #selector(MainWindowController.sortByExtension(_:)), keyEquivalent: "2")
        view.addItem(withTitle: "Sort by Size", action: #selector(MainWindowController.sortBySize(_:)), keyEquivalent: "3")
        view.addItem(withTitle: "Sort by Date", action: #selector(MainWindowController.sortByDate(_:)), keyEquivalent: "4")
        view.addItem(withTitle: "Calculate Folder Sizes", action: #selector(MainWindowController.calculateFolderSizes(_:)), keyEquivalent: "\r")
            .keyEquivalentModifierMask = [.option, .shift]
        view.addItem(.separator())
        view.addItem(withTitle: "Refresh", action: #selector(MainWindowController.refresh(_:)), keyEquivalent: "r")
        view.addItem(withTitle: "Show Hidden Files", action: #selector(MainWindowController.toggleHidden(_:)), keyEquivalent: ".")
            .keyEquivalentModifierMask = [.command, .shift]
        view.addItem(.separator())
        let appearance = NSMenu()
        for choice in Self.appearances {
            let item = appearance.addItem(withTitle: choice.title, action: #selector(chooseAppearance(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice.value
        }
        view.addItem(submenu: appearance, title: "Appearance")
        view.addItem(.separator())
        // Lists every item of this menu bar by itself: new items need no registration.
        view.addItem(withTitle: "Command Palette…", action: #selector(MainWindowController.showCommandPalette(_:)), keyEquivalent: "k")
        main.addItem(submenu: view, title: "View")

        let go = NSMenu(title: "Go")
        // Through the folders the shown tab went through; disabled at either end.
        go.addItem(withTitle: "Back", action: #selector(MainWindowController.goBack(_:)), keyEquivalent: "[")
        go.addItem(withTitle: "Forward", action: #selector(MainWindowController.goForward(_:)), keyEquivalent: "]")
        go.addItem(withTitle: "History…", action: #selector(MainWindowController.showHistory(_:)), keyEquivalent: "y")
        go.addItem(.separator())
        go.addItem(item("Left Panel Location…", #selector(MainWindowController.chooseLeftLocation(_:)),
                        fkey: NSF1FunctionKey, modifiers: .option))
        go.addItem(item("Right Panel Location…", #selector(MainWindowController.chooseRightLocation(_:)),
                        fkey: NSF2FunctionKey, modifiers: .option))
        go.addItem(.separator())
        go.addItem(withTitle: "Go to Folder…", action: #selector(MainWindowController.goToFolder(_:)), keyEquivalent: "G")
        go.addItem(withTitle: "Edit Visited Folders…", action: #selector(MainWindowController.editVisitedFolders(_:)), keyEquivalent: "")
        go.addItem(withTitle: "Favorites…", action: #selector(MainWindowController.showFavorites(_:)), keyEquivalent: "d")
        go.addItem(withTitle: "Add Current Folder to Favorites", action: #selector(MainWindowController.addFavorite(_:)), keyEquivalent: "")
        go.addItem(withTitle: "Remove Current Folder from Favorites", action: #selector(MainWindowController.removeFavorite(_:)),
                   keyEquivalent: "")
        go.addItem(withTitle: "Home", action: #selector(MainWindowController.goHome(_:)), keyEquivalent: "H")
        go.addItem(withTitle: "Same Folder in Other Panel", action: #selector(MainWindowController.syncOtherPanel(_:)), keyEquivalent: "=")
        main.addItem(submenu: go, title: "Go")

        // Tabs of the active panel. Close, Next and Previous are disabled while it has a single tab.
        let tabs = NSMenu(title: "Tabs")
        tabs.addItem(withTitle: "New Tab", action: #selector(MainWindowController.newTab(_:)), keyEquivalent: "t")
        tabs.addItem(withTitle: "Close Tab", action: #selector(MainWindowController.closeTab(_:)), keyEquivalent: "w")
        tabs.addItem(withTitle: "Next Tab", action: #selector(MainWindowController.nextTab(_:)), keyEquivalent: "\t")
            .keyEquivalentModifierMask = .control
        tabs.addItem(withTitle: "Previous Tab", action: #selector(MainWindowController.previousTab(_:)), keyEquivalent: "\t")
            .keyEquivalentModifierMask = [.control, .shift]
        // Retitled "Unlock Tab" by menu validation on a locked tab.
        tabs.addItem(withTitle: "Lock Tab", action: #selector(MainWindowController.toggleTabLock(_:)), keyEquivalent: "l")
        main.addItem(submenu: tabs, title: "Tabs")

        let commands = NSMenu(title: "Commands")
        commands.addItem(item("Open Terminal Here", #selector(MainWindowController.openTerminal(_:)), fkey: NSF9FunctionKey))
        commands.addItem(item("Run Command…", #selector(MainWindowController.focusCommandBar(_:)),
                              fkey: NSF9FunctionKey, modifiers: .shift))
        let terminals = NSMenu()
        for app in Terminal.apps {
            terminals.addItem(withTitle: app.name, action: #selector(MainWindowController.chooseTerminalApp(_:)), keyEquivalent: "")
                .representedObject = app.bundleIdentifier
        }
        commands.addItem(submenu: terminals, title: "Terminal App")
        commands.addItem(.separator())
        commands.addItem(item("Find Files…", #selector(MainWindowController.findFiles(_:)),
                              fkey: NSF7FunctionKey, modifiers: .option))
        commands.addItem(withTitle: "Feed Results to Panel", action: #selector(MainWindowController.feedResultsToPanel(_:)),
                         keyEquivalent: "F")
        commands.addItem(.separator())
        commands.addItem(item("Compare Folders", #selector(MainWindowController.compareFolders(_:)),
                              fkey: NSF2FunctionKey, modifiers: .shift))
        commands.addItem(withTitle: "Synchronize Folders…", action: #selector(MainWindowController.synchronizeFolders(_:)),
                         keyEquivalent: "s").keyEquivalentModifierMask = .control
        main.addItem(submenu: commands, title: "Commands")

        return main
    }

    private func item(_ title: String, _ action: Selector, fkey: Int, modifiers: NSEvent.ModifierFlags = []) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: String(Character(UnicodeScalar(UInt16(fkey))!)))
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}

private extension NSMenu {
    func addItem(submenu: NSMenu, title: String) {
        let host = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        submenu.title = title
        host.submenu = submenu
        addItem(host)
    }
}
