import AppKit
import Foundation
import Testing
@testable import TotalishCommander
@testable import TotalishCore

/// End-to-end AppKit smoke tests covering the touched UI files:
/// PanelController, PanelViews, MainWindowController, LocationPicker, CommandPalette, Tabs.
@MainActor
@Suite(.serialized) struct PerformanceSmokeTests {
    func wait(_ what: Comment, until done: () -> Bool) async throws {
        for _ in 0..<100 where !done() { try await Task.sleep(for: .milliseconds(25)) }
        #expect(done(), what)
    }

    @Test func panelControllerCellsIconsFilterAndHasSelectedSources() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tc-ui-smoke-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Fake.app"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Folder"), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: root.appendingPathComponent("alpha.txt"))
        try Data("secret".utf8).write(to: root.appendingPathComponent(".hidden"))
        try Data("café".utf8).write(to: root.appendingPathComponent("cafe\u{301}.md"))

        let panel = PanelController(directory: root, sortOrder: .default)
        _ = panel.view
        panel.showHidden = true
        #expect(panel.navigate(to: root))

        // Verify all 4 columns render cleanly and icons are populated (including .., folder, .app, files).
        for row in 0..<panel.items.count {
            for col in panel.table.tableColumns {
                let cell = try #require(panel.tableView(panel.table, viewFor: col, row: row) as? FileCellView)
                // A new cell's label starts in the system label color: it must get the theme's.
                #expect(cell.textField?.textColor != .labelColor)
                #expect([Theme.text, Theme.dimText, Theme.marked].contains(cell.textField?.textColor))
                if col.identifier.rawValue == "name" {
                    #expect(cell.imageView?.image != nil)
                }
            }
        }

        // hasSelectedSources must match !selectedSources.isEmpty in every state.
        panel.table.moveCursor(to: 0) // ".."
        #expect(panel.hasSelectedSources == !panel.selectedSources.isEmpty && !panel.hasSelectedSources)
        panel.table.moveCursor(to: 1)
        #expect(panel.hasSelectedSources == !panel.selectedSources.isEmpty && panel.hasSelectedSources)
        panel.markAll()
        #expect(panel.hasSelectedSources == !panel.selectedSources.isEmpty && panel.hasSelectedSources)

        // Quick filter (compiledFilter + Unicode NFD/NFC + hidden marks).
        panel.setFilter("caf\u{E9}")
        #expect(panel.isFiltering)
        #expect(panel.items.map(\.name) == ["..", "cafe\u{301}.md"])
        panel.setFilter("zzz_no_match")
        #expect(panel.items.map(\.name) == [".."])
        panel.table.moveCursor(to: 0)
        #expect(!panel.hasSelectedSources && panel.selectedSources.isEmpty)
        panel.setFilter("")
        #expect(!panel.isFiltering)
    }

    @Test func reloadInBackgroundPicksUpFilesAndRespectsSortChange() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tc-bg-reload-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: root.appendingPathComponent("a.txt"))
        try Data("bb".utf8).write(to: root.appendingPathComponent("b.log"))

        let panel = PanelController(directory: root, sortOrder: .init(key: .name))
        _ = panel.view
        #expect(panel.navigate(to: root))
        panel.table.moveCursor(to: 1)

        // External file appears; reloadInBackground picks it up off the main thread.
        try Data("ccc".utf8).write(to: root.appendingPathComponent("c.md"))
        panel.reloadInBackground(keepSizes: true)
        try await wait("background reload adds c.md") { panel.items.contains { $0.name == "c.md" } }
        #expect(panel.cursorItem?.name == "a.txt")

        // Changing sort while a background reload is in flight: its result still arrives, in the new order.
        try Data("dddd".utf8).write(to: root.appendingPathComponent("d.csv"))
        panel.reloadInBackground(keepSizes: true)
        panel.sort(by: .ext)
        try await wait("background reload adds d.csv") { panel.items.contains { $0.name == "d.csv" } }
        #expect(panel.sortOrder.key == .ext)
        #expect(panel.items.dropFirst().map(\.fileExtension) == ["csv", "log", "md", "txt"])
    }

    @Test func locationPickerAndCommandPaletteCellReuseKeepsColors() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)

        // LocationPicker: cell reuse + refresh().
        var places = [
            PickerLocation(title: "This Mac", detail: "/Users/test", available: true, target: .local(URL(fileURLWithPath: "/tmp"))),
            PickerLocation(title: "Offline Box", detail: "linux · Tailscale · offline", available: false, target: nil),
        ]
        let picker = LocationPicker.show(on: window, title: "Go to", locations: places, results: { _ in places }) { _ in }
        let sheet = try #require(window.attachedSheet)
        let scroll = try #require(sheet.contentView?.subviews.compactMap { $0 as? NSScrollView }.first)
        let table = try #require(scroll.documentView as? NSTableView)
        table.reloadData()
        let row0 = try #require(picker.tableView(table, viewFor: table.tableColumns.first, row: 0) as? FileCellView)
        let row1 = try #require(picker.tableView(table, viewFor: table.tableColumns.first, row: 1) as? FileCellView)
        #expect(row0.textField?.textColor == Theme.text)
        #expect(row1.textField?.textColor == Theme.dimText)

        // Append async peer and refresh: selection preserved and new row appears.
        places.append(PickerLocation(title: "Peer", detail: "macos · Tailscale", available: true, target: .remote(host: "peer")))
        picker.refresh()
        #expect(picker.numberOfRows(in: table) == 3)
        window.endSheet(sheet)

        // Two visited folders with the same name: the selected one stays selected when machines arrive above.
        var rows = [
            PickerLocation(title: "src", detail: "~/a/src", available: true, target: .path("~/a/src")),
            PickerLocation(title: "src", detail: "~/b/src", available: true, target: .path("~/b/src")),
        ]
        let twins = LocationPicker.show(on: window, title: "Go to", locations: rows, results: { _ in rows }) { _ in }
        let twinsSheet = try #require(window.attachedSheet)
        let twinsScroll = try #require(twinsSheet.contentView?.subviews.compactMap { $0 as? NSScrollView }.first)
        let twinsTable = try #require(twinsScroll.documentView as? NSTableView)
        twinsTable.selectRowIndexes([1], byExtendingSelection: false)
        rows.insert(PickerLocation(title: "Peer", detail: "macos · Tailscale", available: true, target: .remote(host: "peer")), at: 0)
        twins.refresh()
        #expect(twinsTable.selectedRow == 2) // ~/b/src, moved down by the new row, not ~/a/src
        window.endSheet(twinsSheet)

        // CommandPalette: cell reuse keeps colors for enabled and disabled rows.
        let menu = AppDelegate().buildMenu()
        let commands = PaletteCommand.all(in: menu)
        #expect(!commands.isEmpty)
        CommandPalette.show(on: window, commands: commands)
        let paletteSheet = try #require(window.attachedSheet)
        let pScroll = try #require(paletteSheet.contentView?.subviews.compactMap { $0 as? NSScrollView }.first)
        let pTable = try #require(pScroll.documentView as? NSTableView)
        pTable.reloadData()
        if let delegate = pTable.delegate {
            for r in 0..<min(5, commands.count) {
                let cell = try #require(delegate.tableView?(pTable, viewFor: pTable.tableColumns.first, row: r) as? FileCellView)
                #expect(cell.textField?.textColor == (commands[r].enabled ? Theme.text : Theme.dimText))
            }
        }
        window.endSheet(paletteSheet)
    }

    @Test func lazyBackgroundTabsToggleHiddenAndAsyncHistoryPersist() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tc-tabs-lazy-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let d1 = root.appendingPathComponent("one"), d2 = root.appendingPathComponent("two")
        try FileManager.default.createDirectory(at: d1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: d2, withIntermediateDirectories: true)
        try Data("h".utf8).write(to: d2.appendingPathComponent(".dotfile"))

        // Restored background tab does not load its view until first selected.
        let saved = try #require(SavedTabs(open: [(d1, .default, false), (d2, .default, false)], active: 0))
        let side = PanelSide(saved)
        _ = side.view
        #expect(side.tabs[0].isViewLoaded)
        #expect(!side.tabs[1].isViewLoaded)

        // Setting showHidden on unloaded tab takes effect when selected later.
        side.tabs[1].showHidden = true
        side.select(1, focus: false)
        #expect(side.tabs[1].isViewLoaded)
        #expect(side.current.items.contains { $0.name == ".dotfile" })

        // MainWindowController async visited-folders.txt write + windowDidBecomeKey background refresh.
        let histFile = root.appendingPathComponent("visited-folders.txt")
        let wc = MainWindowController(historyFile: histFile)
        // Both shown panels in scratch folders: toggling hidden files lists them again, and must not list the user's.
        wc.right.navigate(to: d1)
        wc.left.navigate(to: d1)
        wc.left.navigate(to: d2)
        try await wait("async visited-folders.txt is written") {
            ((try? String(contentsOf: histFile, encoding: .utf8)) ?? "").contains(d2.path)
        }
        wc.toggleHidden(nil)
        #expect(wc.left.items.contains { $0.name == ".dotfile" } == wc.left.showHidden)
    }
}
