import AppKit
import Foundation
import os
import Testing
@testable import TotalishCommander
@testable import TotalishCore

/// The window's own commands, driven without showing it. Folders are scratch ones under the temporary
/// directory, remote ones go through the sftp loopback, and the list of visited folders is a scratch file.
/// Nothing here may end in a message: that is a modal alert, which no one answers.
@MainActor
@Suite(.serialized) final class MainWindowTests {
    let root: URL
    let controller: MainWindowController

    init() throws {
        SFTP.loopbackUsers.withLock { $0 += 1 }
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tc-window-\(UUID().uuidString)").resolvingSymlinksInPath()
        for folder in ["source", "target"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        controller = MainWindowController(historyFile: root.appendingPathComponent("visited-folders.txt"))
        // Both panels in scratch folders from the start: whatever refreshes them must not list the user's.
        controller.left.navigate(to: root.appendingPathComponent("source"))
        controller.right.navigate(to: root.appendingPathComponent("target"))
    }

    deinit {
        SFTP.loopbackUsers.withLock { $0 -= 1 }
        try? FileManager.default.removeItem(at: root)
    }

    func wait(_ what: Comment, until done: () -> Bool) async throws {
        for _ in 0..<100 where !done() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(done(), what)
    }

    @Test func aRemoteTargetTabInTheBackgroundIsListedAgainAfterATransfer() async throws {
        let remote = URL.remote(host: SFTP.loopbackHost, path: root.appendingPathComponent("target").path)
        let target = controller.right
        target.navigate(to: remote)
        try await wait("the remote folder is listed") { target.directory == remote }
        let origin = controller.origin // a copy from the left panel to this tab starts …
        #expect(origin.active === controller.left && origin.other === target)
        controller.rightSide.newTab()
        try await wait("the new tab arrives") { controller.rightSide.tabs.count == 2 }
        #expect(controller.right !== target) // … and the tab is in the background when it ends

        try Data("x".utf8).write(to: root.appendingPathComponent("target/arrived.txt"))
        controller.finish([], from: origin)

        try await wait("the target tab shows the file") { target.items.contains { $0.name == "arrived.txt" } }
    }

    // MARK: - Find files

    /// A locked tab gets a new tab for the results. On a remote machine or inside an archive that tab is
    /// only there once its folder is listed: the results are shown in it then.
    @Test(arguments: [true, false])
    func feedingALockedTabOnARemoteFolderOrInAnArchiveShowsTheResultsInANewTab(remote: Bool) async throws {
        let source = root.appendingPathComponent("source")
        try Data("x".utf8).write(to: source.appendingPathComponent("found.txt"))
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "pack.zip", "found.txt"]
        zip.currentDirectoryURL = source
        try zip.run()
        zip.waitUntilExit()
        // The tab shows a remote folder, or the inside of an archive (with the results of an earlier search).
        let searched = remote ? URL.remote(host: SFTP.loopbackHost, path: source.path) : source
        let shown = remote ? searched : URL.archive(source.appendingPathComponent("pack.zip"))
        let locked = controller.left
        locked.navigate(to: shown)
        try await wait("the tab is listed") { locked.directory == shown }
        controller.leftSide.toggleLock()

        controller.feed([searched.child("found.txt")], in: searched)

        try await wait("the results are in a new tab") { controller.leftSide.tabs.count == 2 && controller.left.directory.isSearch }
        #expect(controller.left.items.map(\.title) == ["..", "found.txt"])
        #expect(controller.left.directory.searchRoot == searched)
        #expect(controller.leftSide.tabs[0] === locked && locked.isLocked && locked.directory == shown)
    }

    // MARK: - New file (⇧F4)

    /// What ⇧F4 does once the name is typed. The editor is not opened here: the file it would get is noted.
    private func createFile(_ name: String) async throws -> URL {
        var opened: URL?
        controller.createFile(name) { opened = $0 }
        try await wait("\(name) is handed to the editor") { opened != nil }
        return try #require(opened)
    }

    @Test func aNewFileIsCreatedEmptyAndTheCursorLandsOnIt() async throws {
        let source = root.appendingPathComponent("source")
        for name in ["a.txt", "z.txt"] { try Data("x".utf8).write(to: source.appendingPathComponent(name)) }
        let panel = controller.left
        panel.reload()
        panel.table.moveCursor(to: 1)

        let opened = try await createFile("notes.txt")

        #expect(opened == source.appendingPathComponent("notes.txt"))
        #expect(try Data(contentsOf: opened).isEmpty)
        #expect(panel.items.map(\.name) == ["..", "a.txt", "notes.txt", "z.txt"])
        #expect(panel.cursorItem?.name == "notes.txt")
    }

    @Test func anExistingFileIsOpenedAsItIsAndTheMarksStay() async throws {
        let source = root.appendingPathComponent("source")
        for name in ["a.txt", "notes.txt"] { try Data("kept".utf8).write(to: source.appendingPathComponent(name)) }
        let panel = controller.left
        panel.reload()
        panel.markAll()
        panel.table.moveCursor(to: 1)

        let opened = try await createFile("notes.txt")

        #expect(opened == source.appendingPathComponent("notes.txt"))
        #expect(try Data(contentsOf: opened) == Data("kept".utf8))
        #expect(panel.cursorItem?.name == "notes.txt" && panel.marked.count == 2)
    }

    /// Where upper and lower case are one (the usual Mac volume), `readme.md` is the `README.md` that is there.
    @Test func anExistingFileTypedInOtherCaseGetsTheCursorToo() async throws {
        let source = root.appendingPathComponent("source")
        for name in ["README.md", "z.txt"] { try Data("kept".utf8).write(to: source.appendingPathComponent(name)) }
        guard FileManager.default.fileExists(atPath: source.appendingPathComponent("readme.md").path) else { return }
        let panel = controller.left
        panel.reload()
        panel.table.moveCursor(to: 2)

        let opened = try await createFile("readme.md")

        #expect(try Data(contentsOf: opened) == Data("kept".utf8))
        #expect(panel.items.map(\.name) == ["..", "README.md", "z.txt"])
        #expect(panel.cursorItem?.name == "README.md")
    }

    @Test func aNewFileInANewFolderPutsTheCursorOnTheFolder() async throws {
        let source = root.appendingPathComponent("source")
        try Data("x".utf8).write(to: source.appendingPathComponent("a.txt"))
        let panel = controller.left
        panel.reload()

        let opened = try await createFile("sub/deeper/notes.txt")

        #expect(opened == source.appendingPathComponent("sub/deeper/notes.txt"))
        #expect(try Data(contentsOf: opened).isEmpty)
        #expect(panel.directory == source && panel.cursorItem?.name == "sub")
    }

    /// A locked tab keeps its folder, and a file can be created in it like anywhere else.
    @Test func aNewFileOnARemoteMachineIsCreatedOverSFTPAlsoInALockedTab() async throws {
        let source = root.appendingPathComponent("source")
        try Data("x".utf8).write(to: source.appendingPathComponent("a.txt"))
        let remote = URL.remote(host: SFTP.loopbackHost, path: source.path)
        let panel = controller.left
        panel.navigate(to: remote)
        try await wait("the remote folder is listed") { panel.directory == remote }
        controller.leftSide.toggleLock()
        let tabs = controller.leftSide.tabs.count

        let opened = try await createFile("notes.txt")

        #expect(opened == remote.child("notes.txt")) // what F4 edits through a local copy
        #expect(try Data(contentsOf: source.appendingPathComponent("notes.txt")).isEmpty)
        try await wait("the cursor is on the new file") { panel.cursorItem?.name == "notes.txt" }
        #expect(panel.directory == remote && panel.isLocked && controller.leftSide.tabs.count == tabs) // no new tab
    }

    /// Search results are a list, not a folder: nothing is created in them, as with F7.
    @Test func newFileIsSwitchedOffInSearchResults() async throws {
        let source = root.appendingPathComponent("source")
        try Data("x".utf8).write(to: source.appendingPathComponent("found.txt"))
        let item = NSMenuItem(title: "", action: #selector(MainWindowController.newFile(_:)), keyEquivalent: "")
        #expect(controller.validateMenuItem(item))

        controller.feed([source.appendingPathComponent("found.txt")], in: source)
        try await wait("the results are shown") { controller.left.directory.isSearch }
        #expect(!controller.validateMenuItem(item))

        // With the find window in front, the key does not reach the panel behind it.
        controller.left.navigate(to: source)
        #expect(controller.validateMenuItem(item))
        controller.finder.keyboardInTests = true
        #expect(!controller.validateMenuItem(item))
    }

    /// ⌘. in the find window is for the search. When that has ended, the key must not reach a transfer.
    @Test func inTheFindWindowCommandPeriodLeavesATransferAlone() async throws {
        let release = OSAllocatedUnfairLock(initialState: false)
        controller.enqueue(title: "A copy that takes its time") { progress in
            while !progress.isCancelled, !release.withLock({ $0 }) { usleep(10_000) }
            return []
        }
        let job = try #require(controller.transfers.jobs.last)
        let item = NSMenuItem(title: "", action: #selector(MainWindowController.cancelTransfer(_:)), keyEquivalent: ".")

        controller.finder.keyboardInTests = true
        #expect(!controller.validateMenuItem(item) && item.title == "Stop Search")
        controller.cancelTransfer(nil) // however the command is reached
        #expect(!job.progress.isCancelled)

        controller.finder.keyboardInTests = false
        #expect(controller.validateMenuItem(item) && item.title == "Cancel Transfer")
        controller.cancelTransfer(nil)
        #expect(job.progress.isCancelled)
        release.withLock { $0 = true }
        try await wait("the transfer has ended") { controller.transfers.jobs.isEmpty }
    }

    // MARK: - Favorites

    /// The ⌘D menu lists the favorites, kept in a scratch file next to the visited folders; Add and
    /// Remove follow the active panel's folder, and choosing a favorite respects a locked tab.
    @Test func favoritesAreAddedListedOpenedAndRemoved() async throws {
        let source = root.appendingPathComponent("source"), target = root.appendingPathComponent("target")
        let panel = controller.left
        #expect(controller.favoritesFile == root.appendingPathComponent("favorites.txt"))
        func items() -> [NSMenuItem] { controller.favoritesMenu().items }
        func enabled(_ action: Selector) -> Bool {
            controller.validateMenuItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
        }
        let add = #selector(MainWindowController.addFavorite(_:)), remove = #selector(MainWindowController.removeFavorite(_:))

        #expect(items().map(\.title) == ["No Favorites", "", "Add Current Folder", "Remove Current Folder"])
        #expect(enabled(add) && !enabled(remove))

        controller.addFavorite(nil)
        panel.navigate(to: target)
        controller.addFavorite(nil)
        controller.addFavorite(nil) // a favorite is listed once
        #expect(items().map(\.title) == [source.path, target.path, "", "Add Current Folder", "Remove Current Folder"])
        #expect(!enabled(add) && enabled(remove))
        #expect(try String(contentsOf: controller.favoritesFile, encoding: .utf8).hasSuffix("\(source.path)\n\(target.path)\n"))

        // Choosing a favorite goes there; from a locked tab, in a new tab.
        controller.goToFavorite(items()[0])
        #expect(panel.directory == source)
        controller.leftSide.toggleLock()
        controller.goToFavorite(items()[1])
        try await wait("the favorite opens in a new tab") { controller.leftSide.tabs.count == 2 }
        #expect(controller.left.directory == target && panel.isLocked && panel.directory == source)

        controller.removeFavorite(nil)
        #expect(items().map(\.title) == [source.path, "", "Add Current Folder", "Remove Current Folder"])
        #expect(enabled(add) && !enabled(remove))
    }

    /// A remote folder is a favorite as `host:/path`; the inside of an archive and search results are none.
    @Test func aRemoteFolderIsAFavoriteAndSearchResultsAreNot() async throws {
        let source = root.appendingPathComponent("source")
        let remote = URL.remote(host: SFTP.loopbackHost, path: source.path)
        let panel = controller.left
        let add = NSMenuItem(title: "", action: #selector(MainWindowController.addFavorite(_:)), keyEquivalent: "")
        panel.navigate(to: remote)
        try await wait("the remote folder is listed") { panel.directory == remote }
        controller.addFavorite(nil)
        let favorite = try #require(controller.favoritesMenu().items.first)
        #expect(favorite.title == "\(SFTP.loopbackHost):\(source.path)")

        panel.navigate(to: source)
        controller.goToFavorite(favorite)
        try await wait("the remote favorite is listed") { panel.directory == remote }

        controller.feed([], in: source)
        try await wait("the results are shown") { panel.directory.isSearch }
        #expect(!controller.validateMenuItem(add))
        controller.addFavorite(nil)
        #expect(controller.favoritesMenu().items.count == 4) // still the one favorite
    }

    // MARK: - Command palette

    /// The palette's commands as ⌘K lists them now: from the app's menu, validated by this window.
    /// (No window is shown here, so the menu items are pointed at the controller the responder chain
    /// would lead them to.)
    private func palette() -> [String: PaletteCommand] {
        let menu = AppDelegate().buildMenu()
        func aim(_ menu: NSMenu) {
            for item in menu.items {
                if let submenu = item.submenu { aim(submenu) }
                if let action = item.action, controller.responds(to: action) { item.target = controller }
            }
        }
        aim(menu)
        return Dictionary(PaletteCommand.all(in: menu).map { ($0.title, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The palette runs nothing that menu validation has switched off: inside an archive that is
    /// everything that would change it.
    @Test func thePaletteDoesNotRunWhatAnArchiveSwitchesOff() async throws {
        let source = root.appendingPathComponent("source")
        for name in ["a.txt", "b.txt"] { try Data("x".utf8).write(to: source.appendingPathComponent(name)) }
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "pack.zip", "a.txt", "b.txt"]
        zip.currentDirectoryURL = source
        try zip.run()
        zip.waitUntilExit()
        let panel = controller.left
        let readOnly = ["New Folder…", "New File…", "Move to Trash…", "Rename…", "Multi-Rename…"]

        // In a folder, with the cursor on a file and files marked, they can run …
        panel.reload()
        panel.markAll()
        panel.table.moveCursor(to: 1)
        var commands = palette()
        for title in readOnly { #expect(commands[title]?.enabled == true, "\(title)") }

        // … inside an archive, in the same state, they cannot: listed, but switched off, and not run.
        let archive = URL.archive(source.appendingPathComponent("pack.zip"))
        panel.navigate(to: archive)
        try await wait("the archive is listed") { panel.directory == archive }
        panel.markAll()
        panel.table.moveCursor(to: 1)
        #expect(panel.selectedSources.count == 2 && panel.cursorItem?.name == "a.txt")
        commands = palette()
        for title in readOnly {
            let command = try #require(commands[title], "\(title)")
            #expect(!command.enabled && command.target as AnyObject? === controller, "\(title)")
            #expect(!command.run(), "\(title)") // had it run, it would have asked or said something: a modal dialog
        }
        #expect(panel.directory == archive && panel.items.map(\.name) == ["..", "a.txt", "b.txt"])
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: source.path)) == ["a.txt", "b.txt", "pack.zip"])

        // What is switched on does run, through the same call.
        let invert = try #require(commands["Invert Selection"])
        #expect(panel.marked.count == 2)
        #expect(invert.enabled && invert.run())
        #expect(panel.marked.isEmpty)

        // With the find window in front, the panel commands are off in the palette as in the menu.
        controller.finder.keyboardInTests = true
        let behind = try #require(palette()["Invert Selection"])
        #expect(!behind.enabled && !behind.run())
        #expect(panel.marked.isEmpty)
    }
}
