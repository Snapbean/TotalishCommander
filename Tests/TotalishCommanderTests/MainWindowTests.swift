import AppKit
import Foundation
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
        controller.left.navigate(to: root.appendingPathComponent("source"))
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
}
