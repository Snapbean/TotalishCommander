import AppKit
import Foundation
import os
import Testing
@testable import TotalishCommander
@testable import TotalishCore

/// Copy Name and Copy Full Path, driven without a window and on a pasteboard of their own: the clipboard
/// of whoever runs the tests is left alone. Folders are scratch ones under the temporary directory, the
/// remote one goes through the sftp loopback.
@MainActor
@Suite(.serialized) final class CopyNamesTests {
    let root: URL
    let source: URL
    let controller: MainWindowController
    let pasteboardName = NSPasteboard.Name("tc-names-\(UUID().uuidString)")
    var pasteboard: NSPasteboard { NSPasteboard(name: pasteboardName) }

    init() throws {
        SFTP.loopbackUsers.withLock { $0 += 1 }
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tc-names-\(UUID().uuidString)").resolvingSymlinksInPath()
        source = root.appendingPathComponent("source")
        for folder in ["source/a folder", "target"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for file in ["one.txt", "two.txt", "three.md", "a folder/inner.txt"] {
            try Data(file.utf8).write(to: source.appendingPathComponent(file))
        }
        controller = MainWindowController(historyFile: root.appendingPathComponent("visited-folders.txt"))
        controller.left.navigate(to: source)
        controller.right.navigate(to: root.appendingPathComponent("target"))
    }

    deinit {
        SFTP.loopbackUsers.withLock { $0 -= 1 }
        NSPasteboard(name: pasteboardName).releaseGlobally()
        try? FileManager.default.removeItem(at: root)
    }

    func wait(_ what: Comment, until done: () -> Bool) async throws {
        for _ in 0..<100 where !done() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(done(), what)
    }

    /// What the Copy Name and Copy Full Path commands leave on the pasteboard, for the active (left) panel.
    func copied() -> (names: String?, paths: String?) {
        pasteboard.clearContents()
        controller.copyNames(to: pasteboard)
        let names = pasteboard.string(forType: .string)
        pasteboard.clearContents()
        controller.copyPaths(to: pasteboard)
        return (names, pasteboard.string(forType: .string))
    }

    func cursor(on name: String, in panel: PanelController) throws {
        panel.table.moveCursor(to: try #require(panel.items.firstIndex { $0.title == name }))
    }

    func enabled(_ action: Selector) -> Bool {
        controller.validateMenuItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
    }

    @Test func theFileUnderTheCursorIsCopiedAsOneLineOfPlainText() throws {
        let panel = controller.left
        #expect(controller.active === panel)
        try cursor(on: "two.txt", in: panel)

        let text = copied()
        #expect(text.names == "two.txt")
        #expect(text.paths == source.path + "/two.txt")
        // Text only: the files themselves are what ⌘C offers.
        let types = pasteboard.types ?? []
        #expect(types.contains(.string) && !types.contains(.fileURL) && !types.contains(.panelFile))
        #expect((pasteboard.readObjects(forClasses: [NSURL.self]) ?? []).isEmpty)

        try cursor(on: "a folder", in: panel)
        #expect(copied() == ("a folder", source.path + "/a folder"))
    }

    /// The listing of a folder reached through a link names the files by their real paths; the path
    /// that is copied is the one the panel's header shows.
    @Test func inAFolderReachedThroughALinkThePathIsTheOneThePanelShows() throws {
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        let panel = controller.left
        panel.navigate(to: link)
        try cursor(on: "one.txt", in: panel)
        #expect(panel.directory.path == link.path && panel.cursorItem?.url.path != link.path + "/one.txt")

        #expect(copied() == ("one.txt", link.path + "/one.txt"))
    }

    @Test func theMarkedFilesAreCopiedOnePerLineInThePanelsOrder() throws {
        let panel = controller.left
        try cursor(on: "three.md", in: panel)
        #expect(panel.mark(NamePattern("*o*"), true)) // not the file under the cursor

        var text = copied()
        #expect(text.names == "a folder\none.txt\ntwo.txt")
        #expect(text.paths == ["a folder", "one.txt", "two.txt"].map { source.path + "/" + $0 }.joined(separator: "\n"))

        panel.sort(by: .name) // again: reversed, folders still first
        text = copied()
        #expect(text.names == "a folder\ntwo.txt\none.txt")
    }

    @Test func theParentLinkIsNeverCopiedAndSwitchesTheCommandsOff() throws {
        let panel = controller.left
        panel.table.moveCursor(to: 0)
        #expect(panel.cursorItem?.isParentLink == true)
        pasteboard.clearContents()
        pasteboard.setString("kept", forType: .string)

        #expect(!panel.copyText(ClipboardText.names(of:), to: pasteboard))
        #expect(!panel.copyText(ClipboardText.paths(of:), to: pasteboard))
        #expect(pasteboard.string(forType: .string) == "kept")
        #expect(!enabled(#selector(MainWindowController.copyNames(_:))))
        #expect(!enabled(#selector(MainWindowController.copyFullPaths(_:))))

        // With files marked the cursor may be on "..": the marked ones are copied, without it.
        panel.markAll()
        #expect(copied().names == "a folder\none.txt\nthree.md\ntwo.txt")
        #expect(enabled(#selector(MainWindowController.copyNames(_:))))
        #expect(enabled(#selector(MainWindowController.copyFullPaths(_:))))
    }

    /// The menu items, and with them the command palette, say how many: "Paths" and "Names" for several files.
    @Test func theMenuItemsAreInThePluralWhenSeveralFilesWouldBeCopied() throws {
        let panel = controller.left
        let path = NSMenuItem(title: "", action: #selector(MainWindowController.copyFullPaths(_:)), keyEquivalent: "")
        let name = NSMenuItem(title: "", action: #selector(MainWindowController.copyNames(_:)), keyEquivalent: "")
        func titles() -> [String] {
            #expect(controller.validateMenuItem(path) && controller.validateMenuItem(name))
            return [path.title, name.title]
        }
        try cursor(on: "two.txt", in: panel)
        #expect(titles() == ["Copy Full Path", "Copy Name"])
        #expect(panel.mark(NamePattern("one.txt"), true))
        #expect(titles() == ["Copy Full Path", "Copy Name"]) // one marked file
        #expect(panel.mark(NamePattern("t*"), true))
        #expect(titles() == ["Copy Full Paths", "Copy Names"])
        panel.setFilter("two") // of the three marks one is left to see
        #expect(titles() == ["Copy Full Path", "Copy Name"])
    }

    @Test func marksTheQuickFilterHidesAreNotCopied() throws {
        let panel = controller.left
        panel.markAll()
        panel.setFilter("t*.txt")
        #expect(panel.items.map(\.title) == ["..", "two.txt"])
        #expect(copied() == ("two.txt", source.path + "/two.txt"))

        // With no visible mark it is the file under the cursor, as for F5.
        panel.setFilter("")
        panel.clearMarks()
        #expect(panel.mark(NamePattern("one.txt"), true))
        panel.setFilter("three")
        try cursor(on: "three.md", in: panel)
        #expect(copied().names == "three.md")
    }

    @Test func insideAnArchiveThePathIsTheArchivesPathAndThePathInside() async throws {
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "-r", "pack.zip", "one.txt", "a folder"]
        zip.currentDirectoryURL = source
        try zip.run()
        zip.waitUntilExit()
        let panel = controller.left
        let archive = URL.archive(source.appendingPathComponent("pack.zip"))
        panel.navigate(to: archive)
        try await wait("the archive is listed") { panel.directory == archive }

        panel.markAll()
        var text = copied()
        #expect(text.names == "a folder\none.txt")
        #expect(text.paths == "\(source.path)/pack.zip/a folder\n\(source.path)/pack.zip/one.txt")
        #expect(enabled(#selector(MainWindowController.copyFullPaths(_:)))) // reading is all it takes

        let folder = URL.archive(source.appendingPathComponent("pack.zip"), path: "a folder")
        panel.navigate(to: folder)
        try await wait("the folder in the archive is listed") { panel.directory == folder }
        try cursor(on: "inner.txt", in: panel)
        text = copied()
        #expect(text.names == "inner.txt")
        #expect(text.paths == "\(source.path)/pack.zip/a folder/inner.txt")
    }

    @Test func onARemoteMachineThePathStartsWithTheHost() async throws {
        let panel = controller.left
        let remote = URL.remote(host: SFTP.loopbackHost, path: source.path)
        panel.navigate(to: remote)
        try await wait("the remote folder is listed") { panel.directory == remote }
        #expect(panel.mark(NamePattern("*.txt"), true))

        let text = copied()
        #expect(text.names == "one.txt\ntwo.txt")
        #expect(text.paths == "\(SFTP.loopbackHost):\(source.path)/one.txt\n\(SFTP.loopbackHost):\(source.path)/two.txt")
    }

    @Test func inSearchResultsEachFileHasItsOwnNameAndRealPath() async throws {
        let panel = controller.left
        let found = ["one.txt", "a folder/inner.txt"].map(source.appendingPathComponent)
        panel.showResults(found, in: source)
        try await wait("the results are listed") { panel.directory.isSearch }
        #expect(panel.items.map(\.title) == ["..", "a folder/inner.txt", "one.txt"])

        panel.markAll()
        let text = copied()
        #expect(text.names == "inner.txt\none.txt") // the name alone, not the folder it is shown with
        #expect(text.paths == "\(source.path)/a folder/inner.txt\n\(source.path)/one.txt")
        #expect(enabled(#selector(MainWindowController.copyNames(_:))))
    }

    /// The new items sit next to Copy and Paste, which still go to the panel's files: ⌘C offers them to
    /// Finder as before, and neither of the new keys is one of theirs.
    @Test func commandCAndCommandVStillCopyAndPasteTheFiles() throws {
        let menu = AppDelegate().buildMenu()
        let edit = try #require(menu.items.first { $0.title == "Edit" }?.submenu)
        func item(_ title: String) throws -> NSMenuItem { try #require(edit.items.first { $0.title == title }) }
        let (copy, paste, path, name) = (try item("Copy"), try item("Paste"), try item("Copy Full Path"), try item("Copy Name"))
        #expect(copy.action == #selector(FileTableView.copy(_:)) && copy.keyEquivalent == "c" && copy.keyEquivalentModifierMask == .command)
        #expect(paste.action == #selector(FileTableView.paste(_:)) && paste.keyEquivalent == "v" && paste.keyEquivalentModifierMask == .command)
        #expect(path.action == #selector(MainWindowController.copyFullPaths(_:)))
        #expect(name.action == #selector(MainWindowController.copyNames(_:)))
        #expect(path.keyEquivalent == "c" && path.keyEquivalentModifierMask == [.command, .option])
        #expect(name.keyEquivalent == "C" && name.keyEquivalentModifierMask == [.command, .option])
        // No other item of the menu bar has either key.
        func all(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { $0.submenu.map(all) ?? [$0] } }
        for mine in [path, name] {
            let same = all(menu).filter {
                $0.keyEquivalent == mine.keyEquivalent && $0.keyEquivalentModifierMask == mine.keyEquivalentModifierMask
            }
            #expect(same.count == 1, "\(mine.title)")
        }

        let panel = controller.left
        try cursor(on: "two.txt", in: panel)
        #expect(panel.table.validateUserInterfaceItem(copy))
        #expect(panel.pasteboardSources.map(\.lastPathComponent) == ["two.txt"])
        // The text that Copy Full Path leaves is nothing ⌘V would paste as a file.
        #expect(copied().paths == source.path + "/two.txt")
        #expect(controller.right.pastedSources(from: pasteboard).isEmpty)
    }
}
