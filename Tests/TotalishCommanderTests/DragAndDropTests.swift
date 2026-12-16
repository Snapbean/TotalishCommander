import AppKit
import Foundation
import Testing
@testable import TotalishCommander
@testable import TotalishCore

/// Drag and drop, driven without a mouse: what a panel puts on the pasteboard, where a drop goes, and the
/// transfer a drop starts. Folders are scratch ones under the temporary directory.
/// Nothing here may end in a message: that is a modal alert, which no one answers.
@MainActor
@Suite(.serialized) final class DragAndDropTests {
    let root: URL
    let source: URL
    let target: URL
    let controller: MainWindowController

    init() throws {
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tc-drag-\(UUID().uuidString)").resolvingSymlinksInPath()
        source = root.appendingPathComponent("source")
        target = root.appendingPathComponent("target")
        for folder in ["source/a folder", "target/sub folder"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for file in ["one.txt", "two.txt", "three.txt"] { try Data(file.utf8).write(to: source.appendingPathComponent(file)) }
        controller = MainWindowController(historyFile: root.appendingPathComponent("visited-folders.txt"))
        controller.left.navigate(to: source)
        controller.right.navigate(to: target)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    func wait(_ what: Comment, until done: () -> Bool) async throws {
        for _ in 0..<100 where !done() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(done(), what)
    }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }

    func row(_ name: String, in panel: PanelController) throws -> Int {
        try #require(panel.items.firstIndex { $0.title == name })
    }

    // MARK: - Dragging out

    @Test func theTableAsksThePanelAboutDragsAndDrops() {
        let panel = controller.left
        _ = panel.view
        #expect(panel.responds(to: #selector(NSTableViewDataSource.tableView(_:pasteboardWriterForRow:))))
        #expect(panel.responds(to: #selector(NSTableViewDataSource.tableView(_:validateDrop:proposedRow:proposedDropOperation:))))
        #expect(panel.responds(to: #selector(NSTableViewDataSource.tableView(_:acceptDrop:row:dropOperation:))))
        #expect(panel.responds(to: #selector(NSTableViewDataSource.tableView(_:draggingSession:willBeginAt:forRowIndexes:))))
        #expect(panel.table.registeredDraggedTypes.contains(.fileURL))
    }

    @Test func aDragCarriesTheMarkedFilesOrElseTheDraggedRow() throws {
        let panel = controller.left
        #expect(panel.dragSources(at: 0).isEmpty) // ".." is not dragged
        #expect(panel.tableView(panel.table, pasteboardWriterForRow: 0) == nil)
        #expect(panel.dragSources(at: try row("two.txt", in: panel)).map(\.lastPathComponent) == ["two.txt"])
        #expect(panel.dragSources(at: try row("a folder", in: panel)).map(\.lastPathComponent) == ["a folder"])

        #expect(panel.mark(NamePattern("t*.txt"), true))
        #expect(panel.dragSources(at: try row("one.txt", in: panel)).map(\.lastPathComponent) == ["three.txt", "two.txt"])
        // Marks the quick filter hides don't count, as for F5.
        panel.setFilter("one")
        #expect(panel.dragSources(at: try row("one.txt", in: panel)).map(\.lastPathComponent) == ["one.txt"])
    }

    @Test func otherAppsGetTheFilesOnThisMacAsFileURLs() throws {
        let pasteboard = NSPasteboard(name: .init("tc-drag-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let local = [source.appendingPathComponent("one.txt"), source.appendingPathComponent("a folder", isDirectory: true)]
        let elsewhere = [URL.remote(host: "workserver", path: "/home/mira/notes.txt"),
                         URL.archive(root.appendingPathComponent("files.zip"), path: "inside.txt")]
        PanelController.write(local + elsewhere, to: pasteboard)

        #expect(pasteboard.pasteboardItems?.count == 4)
        #expect(pasteboard.pasteboardItems?.allSatisfy { $0.types.contains(.panelFile) } == true)
        // A file on a remote machine or in an archive is no file another app could read.
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        #expect(urls?.map(\.path) == local.map(\.path))
    }

    @Test func commandCCopiesTheFilesF5WouldCopyWhenTheyAreOnThisMac() throws {
        let panel = controller.left
        let copy = NSMenuItem(title: "Copy", action: #selector(FileTableView.copy(_:)), keyEquivalent: "c")
        panel.table.selectRowIndexes([try row("two.txt", in: panel)], byExtendingSelection: false)
        #expect(panel.pasteboardSources.map(\.lastPathComponent) == ["two.txt"])
        #expect(panel.table.validateUserInterfaceItem(copy))

        #expect(panel.mark(NamePattern("t*.txt"), true))
        #expect(panel.pasteboardSources.map(\.lastPathComponent) == ["three.txt", "two.txt"])

        panel.clearMarks()
        panel.table.selectRowIndexes([0], byExtendingSelection: false) // ".."
        #expect(panel.pasteboardSources.isEmpty)
        #expect(!panel.table.validateUserInterfaceItem(copy))
    }

    @Test func commandVPastesTheFilesOnThisMacFromThePasteboard() throws {
        let pasteboard = NSPasteboard(name: .init("tc-paste-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let panel = controller.right
        #expect(panel.pastedSources(from: pasteboard).isEmpty)

        // What Finder's ⌘C leaves: file URLs.
        let outside = root.appendingPathComponent("from finder.txt")
        try Data("x".utf8).write(to: outside)
        pasteboard.clearContents()
        pasteboard.writeObjects([outside as NSURL])
        #expect(panel.pastedSources(from: pasteboard).map(\.path) == [outside.path])

        // What a panel's ⌘C leaves; a file on a remote machine is none to paste.
        PanelController.write([source.appendingPathComponent("one.txt"), .remote(host: "workserver", path: "/home/mira/notes.txt")],
                              to: pasteboard)
        #expect(panel.pastedSources(from: pasteboard).map(\.lastPathComponent) == ["one.txt"])
    }

    // MARK: - Dropping

    @Test func aDropGoesIntoTheFolderRowItIsOnOrElseIntoThePanelsFolder() throws {
        let panel = controller.right
        let folder = try row("sub folder", in: panel)
        #expect(panel.dropTarget(row: folder, on: true).row == folder)
        #expect(panel.dropTarget(row: folder, on: true).destination == panel.items[folder].url)
        // Between two rows, on "..", on a file and below the last row: the folder the panel shows.
        try Data("x".utf8).write(to: target.appendingPathComponent("file.txt"))
        panel.reload()
        for (row, on) in [(folder, false), (0, true), (try row("file.txt", in: panel), true), (panel.items.count, false), (-1, true)] {
            #expect(panel.dropTarget(row: row, on: on).row == -1)
            #expect(panel.dropTarget(row: row, on: on).destination == panel.directory)
        }
    }

    @Test func aDropIsACopyAndAMoveWithCommandHeld() {
        #expect(PanelController.operation(move: false, allowed: .every) == .copy)
        #expect(PanelController.operation(move: true, allowed: .every) == .move)
        #expect(PanelController.operation(move: true, allowed: .generic) == .generic) // what ⌘ leaves of a drag
        // A panel offers other apps copies only, and an app that offers no copy gets none taken.
        #expect(PanelController.operation(move: true, allowed: .copy) == nil)
        #expect(PanelController.operation(move: false, allowed: [.move, .generic]) == nil)
        #expect(PanelController.operation(move: false, allowed: []) == nil)
    }

    @Test func aDropFromTheOtherPanelCopiesThroughTheQueueAndClearsTheMarks() async throws {
        let (left, right) = (controller.left, controller.right)
        #expect(left.mark(NamePattern("t*.txt"), true))
        let sources = left.dragSources(at: try row("one.txt", in: left))

        controller.panel(right, dropped: sources, from: left, into: right.directory, move: false)

        try await wait("the files arrive") { exists("target/two.txt") && exists("target/three.txt") }
        try await wait("the transfer has ended") { controller.transfers.jobs.isEmpty }
        #expect(exists("source/two.txt") && exists("source/three.txt") && !exists("target/one.txt"))
        try await wait("the target panel lists them") { right.items.contains { $0.name == "two.txt" } }
        #expect(left.marked.isEmpty) // as after F5
    }

    @Test func aDropOnAFolderRowMovesIntoThatFolder() async throws {
        let (left, right) = (controller.left, controller.right)
        let destination = right.dropTarget(row: try row("sub folder", in: right), on: true).destination

        controller.panel(right, dropped: left.dragSources(at: try row("a folder", in: left)), from: left,
                         into: destination, move: true)

        try await wait("the folder arrives") { exists("target/sub folder/a folder") }
        try await wait("the transfer has ended") { controller.transfers.jobs.isEmpty }
        #expect(!exists("source/a folder"))
        try await wait("the source panel no longer lists it") { !left.items.contains { $0.name == "a folder" } }
    }

    @Test func filesDroppedFromAnotherAppAreCopiedIntoThePanel() async throws {
        let outside = root.appendingPathComponent("from finder.txt")
        try Data("x".utf8).write(to: outside)

        controller.panel(controller.left, dropped: [outside], from: nil, into: controller.left.directory, move: false)

        try await wait("the file arrives") { exists("source/from finder.txt") }
        try await wait("the transfer has ended") { controller.transfers.jobs.isEmpty }
        #expect(exists("from finder.txt"))
        try await wait("the panel lists it") { controller.left.items.contains { $0.name == "from finder.txt" } }
    }
}
