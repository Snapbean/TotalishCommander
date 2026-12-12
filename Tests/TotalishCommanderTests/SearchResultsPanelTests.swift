import AppKit
import Foundation
import Testing
@testable import TotalishCommander
@testable import TotalishCore

/// Search results fed to a panel tab, driven without a window. Folders are scratch ones under the temporary directory.
@MainActor
final class SearchResultsPanelTests {
    let root: URL
    let files: [URL]

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tc-found-\(UUID().uuidString)").resolvingSymlinksInPath()
        files = ["a b.txt", "sub folder/a b.txt", "sub folder/note.md"].map(root.appendingPathComponent)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sub folder"), withIntermediateDirectories: true)
        for file in files { try Data("x".utf8).write(to: file) }
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// A side whose one tab shows `root`, with the files fed to it as search results.
    func results() async throws -> (PanelSide, PanelController) {
        let side = PanelSide(SavedTabs(open: [(root, .default, false)], active: 0)!)
        let window = FakeWindow()
        window.side = side
        side.tabs.forEach { $0.delegate = window }
        _ = side.view
        let panel = side.current
        panel.navigate(to: root)
        panel.showResults(files, in: root)
        try await wait("the results are listed") { panel.directory.isSearch }
        return (side, panel)
    }

    func wait(_ what: Comment, until done: () -> Bool) async throws {
        for _ in 0..<100 where !done() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(done(), what)
    }

    @Test func listsTheFilesWithTheirFolders() async throws {
        let (_, panel) = try await results()
        #expect(panel.directory == .searchResults(in: root))
        #expect(panel.items.map(\.title) == ["..", "a b.txt", "sub folder/a b.txt", "sub folder/note.md"])
        // The entries are the files, under their own names: that is what commands and local copies go by.
        #expect(panel.items.map(\.name) == ["..", "a b.txt", "a b.txt", "note.md"])
        #expect(panel.items.dropFirst().map(\.url.path) == files.map(\.path))
    }

    @Test func patternsAndTheFilterGoByTheFileName() async throws {
        let (_, panel) = try await results()
        #expect(!panel.mark(NamePattern("sub*"), true)) // the folder a file is in is not its name
        #expect(panel.mark(NamePattern("a b*"), true))
        #expect(panel.selectedSources.map(\.path) == [files[0].path, files[1].path])
        panel.setFilter("folder")
        #expect(panel.items.map(\.title) == [".."])
        panel.setFilter("note")
        #expect(panel.items.map(\.title) == ["..", "sub folder/note.md"])
    }

    @Test func aRefreshKeepsTheCursorAndDropsWhatIsGone() async throws {
        let (_, panel) = try await results()
        // Two results have the same name: the cursor stays on the one it was on.
        panel.table.moveCursor(to: 2)
        panel.reload()
        try await Task.sleep(for: .milliseconds(300))
        #expect(panel.cursorItem?.url.path == files[1].path)

        try FileManager.default.removeItem(at: files[1])
        panel.reload()
        try await wait("the deleted file leaves the list") { panel.items.count == 3 }
        #expect(panel.items.map(\.title) == ["..", "a b.txt", "sub folder/note.md"])
        #expect(panel.directory.isSearch)
    }

    @Test func resultsStayInTheirTab() async throws {
        let (side, panel) = try await results()
        side.newTab()
        try await wait("the new tab is there") { side.tabs.count == 2 }
        // A new tab has no results to show: it shows the folder that was searched.
        #expect(side.current !== panel && side.current.directory.path == root.path && !side.current.directory.isSearch)
        // ".." in the results leads back to that folder as well.
        #expect(panel.directory.parentDirectory?.path == root.path)
    }
}
