import AppKit
import Testing
@testable import TotalishCommander

/// The command palette against the app's real menu bar, built without a window.
@MainActor
struct CommandPaletteMenuTests {
    let menu: NSMenu
    let commands: [PaletteCommand]

    init() {
        _ = NSApplication.shared // the palette asks NSApp who runs each action
        menu = AppDelegate().buildMenu()
        commands = PaletteCommand.all(in: menu)
    }

    /// Every item of `menu` that does something, with the menus it is in: counted here independently of the palette.
    private func actions(in menu: NSMenu, path: [String] = []) -> [(title: String, menu: String, item: NSMenuItem)] {
        menu.items.flatMap { item -> [(title: String, menu: String, item: NSMenuItem)] in
            if let submenu = item.submenu { return actions(in: submenu, path: path + [item.title]) }
            return item.isSeparatorItem ? [] : [(item.title, path.joined(separator: " › "), item)]
        }
    }

    @Test func listsEveryMenuItemButItself() {
        let expected = actions(in: menu).filter { $0.title != "Command Palette…" }
        #expect(expected.count > 50) // the menus of all features are there
        #expect(commands.map(\.title) == expected.map(\.title))
        #expect(commands.map(\.menu) == expected.map(\.menu))
        #expect(zip(commands, expected).allSatisfy { $0.item === $1.item })
        #expect(Set(commands.map(\.menu)) == ["TotalishCommander", "Files", "Edit", "View", "View › Appearance", "Go",
                                              "Tabs", "Commands", "Commands › Terminal App"])
    }

    @Test func everyKeyEquivalentIsShownInReadableSymbols() {
        let readable = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "⌃⌥⌘⇧⇥↩.="))
        for command in commands {
            #expect(command.shortcut.isEmpty == command.item.keyEquivalent.isEmpty, "\(command.title)")
            #expect(command.shortcut.unicodeScalars.allSatisfy(readable.contains), "\(command.title): \(command.shortcut)")
        }
    }

    @Test func showsTheShortcutsOfAllFeatures() {
        let shortcuts = Dictionary(commands.map { ($0.title, $0.shortcut) }, uniquingKeysWith: { first, _ in first })
        let expected = [
            "Quick Look": "F3", "Edit": "F4", "Copy…": "F5", "Pack…": "⌥F5", "Move…": "F6", "Rename…": "⇧F6",
            "Multi-Rename…": "⌃M", "New Folder…": "F7", "Move to Trash…": "F8", "Pause Transfer": "⌘P",
            "Cancel Transfer": "⌘.", "Undo Multi-Rename": "⌘Z", "Copy": "⌘C", "Paste": "⌘V",
            "Copy Full Path": "⌥⌘C", "Copy Name": "⌥⌘⇧C", "Select All": "⌘A", "Deselect All": "⌘⇧A",
            "Select by Pattern…": "⌘S", "Deselect by Pattern…": "⌘⇧D", "Invert Selection": "⌘I", "Quick Filter": "⌘F",
            "Clear Filter": "", "Sort by Name": "⌘1", "Calculate Folder Sizes": "⌥⇧↩", "Refresh": "⌘R",
            "Show Hidden Files": "⌘⇧.", "Left Panel Location…": "⌥F1", "Right Panel Location…": "⌥F2",
            "Go to Folder…": "⌘⇧G", "Favorites…": "⌘D", "Home": "⌘⇧H", "Same Folder in Other Panel": "⌘=", "New Tab": "⌘T",
            "Close Tab": "⌘W", "Next Tab": "⌃⇥", "Previous Tab": "⌃⇧⇥", "Lock Tab": "⌘L",
            "Open Terminal Here": "F9", "Run Command…": "⇧F9", "Find Files…": "⌥F7", "Feed Results to Panel": "⌘⇧F",
            "Compare Folders": "⇧F2", "Synchronize Folders…": "⌃S",
        ]
        for (title, shortcut) in expected {
            #expect(shortcuts[title] == shortcut, "\(title)")
        }
    }
}
