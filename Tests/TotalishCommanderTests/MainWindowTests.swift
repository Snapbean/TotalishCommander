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
}
