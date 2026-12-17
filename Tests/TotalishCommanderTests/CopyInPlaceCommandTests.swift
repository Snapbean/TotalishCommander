import AppKit
import Foundation
import Testing
@testable import TotalishCommander
@testable import TotalishCore

/// ⇧F5 from the answer of its dialog on, driven without showing the window. Folders are scratch ones
/// under the temporary directory and the remote ones go through the sftp loopback.
/// Nothing here may end in a message: that is a modal alert, which no one answers.
@MainActor
@Suite(.serialized) final class CopyInPlaceCommandTests {
    let root: URL
    let source: URL
    let controller: MainWindowController
    var panel: PanelController { controller.left }

    init() throws {
        SFTP.loopbackUsers.withLock { $0 += 1 }
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tc-copy-here-\(UUID().uuidString)").resolvingSymlinksInPath()
        source = root.appendingPathComponent("source")
        for folder in ["source", "target"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for (name, content) in [("a.txt", "A"), ("b.txt", "B")] {
            try Data(content.utf8).write(to: source.appendingPathComponent(name))
        }
        Self.forgetSavedTabs() // a locked tab saved by another suite would open new tabs here
        controller = MainWindowController(historyFile: root.appendingPathComponent("visited-folders.txt"))
        controller.left.navigate(to: source)
        controller.right.navigate(to: root.appendingPathComponent("target"))
    }

    deinit {
        SFTP.loopbackUsers.withLock { $0 -= 1 }
        try? FileManager.default.removeItem(at: root)
        Self.forgetSavedTabs()
    }

    /// The window saves its tabs in the defaults that all test suites share. These tests don't start from
    /// what was saved there before and remove what they saved when they end; while one runs, its scratch
    /// folders are there for a suite that starts meanwhile. None of them locks a tab.
    private nonisolated static func forgetSavedTabs() {
        for key in ["leftTabs", "rightTabs"] { UserDefaults.standard.removeObject(forKey: key) }
    }

    func wait(_ what: Comment, until done: () -> Bool) async throws {
        for _ in 0..<100 where !done() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(done(), what)
    }

    private func read(_ path: String) -> String? {
        try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private func cursor(on name: String) throws -> FileItem {
        let row = try #require(panel.items.firstIndex { $0.name == name })
        panel.table.moveCursor(to: row)
        return try #require(panel.cursorItem)
    }

    private var menuItem: NSMenuItem {
        NSMenuItem(title: "Copy in Same Folder…", action: #selector(MainWindowController.copyInPlace(_:)), keyEquivalent: "")
    }

    @Test func theFileUnderTheCursorIsCopiedUnderTheProposedNameAndTheCursorEndsOnTheCopy() async throws {
        let item = try cursor(on: "a.txt")
        let proposal = controller.copyInPlaceProposal(for: item)
        #expect(proposal.name == "a (2).txt" && proposal.baseLength == 5)

        controller.copyInPlace(panel.selectedSources, to: proposal.name, from: controller.origin)

        try await wait("the cursor is on the copy") { panel.cursorItem?.name == "a (2).txt" }
        #expect(read("source/a.txt") == "A" && read("source/a (2).txt") == "A")
        #expect(panel.items.map(\.name) == ["..", "a (2).txt", "a.txt", "b.txt"])
        // It stayed in the panel's folder: the other panel got nothing.
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("target").path).isEmpty)
        try await wait("the queue is empty") { controller.transfers.jobs.isEmpty }
    }

    @Test func theMarkedFilesGoIntoATypedFolderThatIsMadeForThem() async throws {
        panel.markAll()
        let sources = panel.selectedSources
        #expect(sources.map(\.lastPathComponent) == ["a.txt", "b.txt"])

        controller.copyInPlace(sources, to: "backup/2026/", from: controller.origin)

        try await wait("the cursor is on the new folder") { panel.cursorItem?.name == "backup" }
        #expect(read("source/backup/2026/a.txt") == "A" && read("source/backup/2026/b.txt") == "B")
        #expect(read("source/a.txt") == "A" && read("source/b.txt") == "B")
        #expect(panel.marked.isEmpty) // like after F5
    }

    @Test func anEmptyAnswerCopiesNothing() async throws {
        _ = try cursor(on: "a.txt")
        controller.copyInPlace(panel.selectedSources, to: "", from: controller.origin)
        #expect(controller.transfers.jobs.isEmpty)
        try await Task.sleep(for: .milliseconds(200))
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: source.path)) == ["a.txt", "b.txt"])
    }

    @Test func theProposalPassesOverANameTheQuickFilterHides() async throws {
        try Data("old".utf8).write(to: source.appendingPathComponent("a (2).txt"))
        panel.reload()
        panel.setFilter("a.txt")
        #expect(panel.items.map(\.name) == ["..", "a.txt"])
        let item = try cursor(on: "a.txt")
        #expect(controller.copyInPlaceProposal(for: item).name == "a (3).txt")
    }

    /// Marks on files the quick filter hides don't count, as for F5.
    @Test func withAQuickFilterOnlyTheVisibleMarkedFilesAreCopied() async throws {
        panel.markAll()
        panel.setFilter("b")
        #expect(panel.selectedSources.map(\.lastPathComponent) == ["b.txt"])
        controller.copyInPlace(panel.selectedSources, to: "b copy.txt", from: controller.origin)
        try await wait("the cursor is on the copy") { panel.cursorItem?.name == "b copy.txt" }
        #expect(read("source/b copy.txt") == "B")
        #expect(panel.items.map(\.name) == ["..", "b copy.txt", "b.txt"])
        #expect(panel.marked.map(\.lastPathComponent) == ["a.txt"]) // the hidden mark stays
    }

    /// A locked tab keeps its folder; the copy stays in it, so no tab is opened and the cursor of the
    /// locked tab ends on the copy.
    @Test func inALockedTabTheCopyArrivesWithoutANewTab() async throws {
        let locked = panel
        controller.leftSide.toggleLock()
        defer { // the lock is saved with the tabs: neither it nor the tabs stay for another suite
            if locked.isLocked { controller.leftSide.toggleLock() }
            Self.forgetSavedTabs()
        }
        let item = try cursor(on: "b.txt")
        controller.copyInPlace([item.url], single: item, to: "kept/", from: controller.origin)
        try await wait("the cursor of the locked tab is on the folder the copy went to") { locked.cursorItem?.name == "kept" }
        #expect(read("source/kept/b.txt") == "B")
        #expect(controller.leftSide.tabs.count == 1 && controller.left === locked)
        #expect(locked.isLocked && locked.directory.path == source.path)
    }

    /// One file with a slash at the end of the answer goes into that folder, which is made for it.
    @Test func aSlashAtTheEndPutsTheFileIntoAFolderMadeForIt() async throws {
        let item = try cursor(on: "a.txt")
        controller.copyInPlace([item.url], to: "backup/", from: controller.origin)
        try await wait("the cursor is on the new folder") { panel.cursorItem?.name == "backup" }
        #expect(panel.cursorItem?.isDirectory == true)
        #expect(read("source/backup/a.txt") == "A" && read("source/a.txt") == "A")
    }

    /// The own name keeps both, for a folder too (which would otherwise be copied into itself), and the
    /// cursor ends on the copy, not on the name that was typed.
    @Test func theOwnNameKeepsBothAndTheCursorEndsOnTheCopy() async throws {
        try FileManager.default.createDirectory(at: source.appendingPathComponent("docs"), withIntermediateDirectories: true)
        try Data("D".utf8).write(to: source.appendingPathComponent("docs/d.txt"))
        try Data("H".utf8).write(to: source.appendingPathComponent(".a (2).txt")) // hidden, and not in the way
        try Data("H".utf8).write(to: source.appendingPathComponent(".hidden"))
        panel.reload()
        var item = try cursor(on: "docs")
        controller.copyInPlace([item.url], single: item, to: "docs", from: controller.origin)
        try await wait("the cursor is on the copy of the folder") { panel.cursorItem?.name == "docs (2)" }
        #expect(read("source/docs (2)/d.txt") == "D" && read("source/docs/d.txt") == "D")
        #expect(read("source/docs/docs/d.txt") == nil)

        item = try cursor(on: "a.txt")
        controller.copyInPlace([item.url], single: item, to: "a.txt", from: controller.origin)
        try await wait("the cursor is on the copy of the file") { panel.cursorItem?.name == "a (2).txt" }
        #expect(read("source/a (2).txt") == "A")
    }

    /// On this Mac the folder itself is asked for the names that are taken: one the panel does not list
    /// (a hidden file, a file that has just arrived) is passed over too.
    @Test func theProposalPassesOverNamesThePanelDoesNotList() throws {
        try Data("x".utf8).write(to: source.appendingPathComponent("a (2).txt"))
        #expect(!panel.allItems.contains { $0.name == "a (2).txt" })
        #expect(controller.copyInPlaceProposal(for: try cursor(on: "a.txt")).name == "a (3).txt")
    }

    /// The cursor belongs to the folder the copy was started in: in another folder the tab went to
    /// meanwhile, an entry of the same name is not what was copied.
    @Test func theCursorIsLeftAloneWhenTheTabShowsAnotherFolderByTheEnd() async throws {
        let other = root.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        for name in ["a (2).txt", "zz.txt"] { try Data("x".utf8).write(to: other.appendingPathComponent(name)) }
        let item = try cursor(on: "a.txt")
        let origin = controller.origin

        controller.copyInPlace([item.url], to: "a (2).txt", from: origin)
        panel.navigate(to: other) // before the copy has ended: its plan is still being made
        _ = try cursor(on: "zz.txt")

        try await wait("the copy is made") { read("source/a (2).txt") == "A" && controller.transfers.jobs.isEmpty }
        try await Task.sleep(for: .milliseconds(200))
        #expect(panel.directory.path == other.path)
        #expect(panel.cursorItem?.name == "zz.txt") // not on the namesake of the copy
    }

    @Test func onARemotePanelTheCopyIsMadeOnThatMachine() async throws {
        let remote = URL.remote(host: SFTP.loopbackHost, path: source.path)
        panel.navigate(to: remote)
        try await wait("the remote folder is listed") { panel.directory == remote && panel.items.count == 3 }
        let item = try cursor(on: "a.txt")
        #expect(item.url.isRemote && controller.validateMenuItem(menuItem))
        #expect(controller.copyInPlaceProposal(for: item).name == "a (2).txt")

        controller.copyInPlace([item.url], to: "a (2).txt", from: controller.origin)
        try await wait("the cursor is on the remote copy") { panel.cursorItem?.name == "a (2).txt" }
        #expect(panel.cursorItem?.url == remote.child("a (2).txt"))
        #expect(read("source/a (2).txt") == "A" && read("source/a.txt") == "A")

        panel.markAll()
        controller.copyInPlace(panel.selectedSources, to: "backup/", from: controller.origin)
        try await wait("the cursor is on the remote folder") { panel.cursorItem?.name == "backup" }
        #expect(read("source/backup/a.txt") == "A" && read("source/backup/a (2).txt") == "A" && read("source/backup/b.txt") == "B")
        #expect(panel.directory == remote)
    }

    // MARK: - Where it is switched off

    @Test func itNeedsAFileUnderTheCursorOrMarkedFiles() throws {
        _ = try cursor(on: "a.txt")
        #expect(controller.validateMenuItem(menuItem))
        panel.table.moveCursor(to: 0)
        #expect(panel.cursorItem?.isParentLink == true && !controller.validateMenuItem(menuItem))
        panel.markAll()
        #expect(controller.validateMenuItem(menuItem))
    }

    @Test func itIsSwitchedOffInsideAnArchiveAndInSearchResults() async throws {
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "pack.zip", "a.txt", "b.txt"]
        zip.currentDirectoryURL = source
        try zip.run()
        zip.waitUntilExit()

        let archive = URL.archive(source.appendingPathComponent("pack.zip"))
        panel.navigate(to: archive)
        try await wait("the archive is listed") { panel.directory == archive }
        _ = try cursor(on: "a.txt")
        #expect(!controller.validateMenuItem(menuItem))

        panel.navigate(to: source)
        panel.showResults([source.appendingPathComponent("a.txt")], in: source)
        try await wait("the results are listed") { panel.directory.isSearch && panel.items.count == 2 }
        _ = try cursor(on: "a.txt")
        #expect(!controller.validateMenuItem(menuItem))

        // What the other panel shows does not matter: the copy stays in this one.
        panel.navigate(to: source)
        controller.right.navigate(to: archive)
        try await wait("the other panel shows the archive") { controller.right.directory == archive }
        _ = try cursor(on: "a.txt")
        #expect(controller.validateMenuItem(menuItem))
    }
}
