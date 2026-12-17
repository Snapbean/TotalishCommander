import AppKit
import Foundation
import Testing
@testable import TotalishCommander
@testable import TotalishCore

/// A tab's back/forward history, driven without a window. Folders are scratch ones under the temporary directory.
@MainActor
final class FolderHistoryPanelTests {
    let root: URL
    let a: URL
    let b: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tc-history-\(UUID().uuidString)").resolvingSymlinksInPath()
        for folder in ["a/sub", "a/docs", "b"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder),
                                                    withIntermediateDirectories: true)
        }
        // Named once they exist: a folder's URL ends in a slash, as the panel has it.
        a = root.appendingPathComponent("a")
        b = root.appendingPathComponent("b")
        for file in ["a/one.txt", "a/two.txt", "a/docs/read me.txt", "b/x.txt", "b/y.txt"] {
            try Data("x".utf8).write(to: root.appendingPathComponent(file))
        }
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// A side whose one tab shows `a`.
    func side() -> (PanelSide, PanelController, FakeWindow) {
        let side = PanelSide(SavedTabs(open: [(a, .default, false)], active: 0)!)
        let window = FakeWindow()
        window.side = side
        side.tabs.forEach { $0.delegate = window }
        _ = side.view
        side.current.navigate(to: a)
        return (side, side.current, window)
    }

    func wait(_ what: Comment, until done: () -> Bool) async throws {
        for _ in 0..<100 where !done() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(done(), what)
    }

    /// Puts the cursor on the entry shown as `title`.
    func cursor(_ panel: PanelController, on title: String) throws {
        panel.table.moveCursor(to: try #require(panel.items.firstIndex { $0.title == title }))
    }

    func locations(_ panel: PanelController) -> [URL] { panel.history.entries.map(\.location) }

    @Test func backAndForwardReturnToTheFolderWithTheCursorWhereItWasLeft() throws {
        let (_, panel, _) = side()
        #expect(locations(panel) == [a] && !panel.history.canGoBack && !panel.history.canGoForward)

        try cursor(panel, on: "two.txt")
        panel.navigate(to: b)
        try cursor(panel, on: "y.txt")
        #expect(locations(panel) == [a, b] && panel.history.index == 1)

        panel.goToHistory(0)
        #expect(panel.directory == a && panel.cursorItem?.name == "two.txt")
        #expect(locations(panel) == [a, b] && panel.history.index == 0 && panel.history.canGoForward)

        panel.goToHistory(1)
        #expect(panel.directory == b && panel.cursorItem?.name == "y.txt")
        #expect(panel.history.index == 1 && !panel.history.canGoForward)

        // A refresh is no step, and going somewhere from an earlier folder forgets what lay ahead.
        panel.reload()
        panel.goToHistory(0)
        panel.navigate(to: a.appendingPathComponent("sub"))
        #expect(locations(panel) == [a, a.appendingPathComponent("sub")] && !panel.history.canGoForward)
        panel.goToHistory(0)
        #expect(panel.directory == a && panel.cursorItem?.name == "two.txt")
    }

    /// The quick filter belongs to the folder it was typed in and goes when that is left; coming back
    /// shows the whole folder, with the cursor on the file it was on.
    @Test func comingBackToAFilteredFolderShowsItWholeWithTheCursorOnTheSameFile() throws {
        let (_, panel, _) = side()
        panel.showFilterField(true)
        panel.setFilter("two")
        #expect(panel.items.map(\.title) == ["..", "two.txt"] && panel.cursorItem?.name == "two.txt")
        panel.navigate(to: b)

        panel.goToHistory(0)

        #expect(!panel.isFiltering && panel.items.count == 5)
        #expect(panel.cursorItem?.name == "two.txt")
    }

    @Test func theInsideOfAnArchiveIsInTheHistoryFolderByFolder() async throws {
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "-r", "pack.zip", "docs", "one.txt"]
        zip.currentDirectoryURL = a
        try zip.run()
        zip.waitUntilExit()
        let (_, panel, window) = side()
        let top = URL.archive(a.appendingPathComponent("pack.zip"))
        let docs = URL.archive(a.appendingPathComponent("pack.zip"), path: "docs")

        try cursor(panel, on: "pack.zip")
        panel.navigate(to: top)
        try await wait("the archive is listed") { panel.directory == top }
        try cursor(panel, on: "one.txt")
        panel.navigate(to: docs)
        try await wait("the folder inside is listed") { panel.directory == docs }
        #expect(locations(panel) == [a, top, docs])

        panel.goToHistory(1)
        try await wait("back at the top of the archive") { panel.directory == top }
        #expect(panel.cursorItem?.name == "one.txt")
        panel.goToHistory(0)
        #expect(panel.directory == a && panel.cursorItem?.name == "pack.zip")
        panel.goToHistory(2) // a jump, as from the history menu
        try await wait("forward into the archive") { panel.directory == docs }
        #expect(panel.items.map(\.name) == ["..", "read me.txt"])
        #expect(locations(panel) == [a, top, docs] && panel.history.index == 2 && window.errors.isEmpty)
    }

    /// An archive is listed in the background. A second ⌘[ before the listing is there goes one folder
    /// further, and ⌘] takes the step back that is still under way.
    @Test func stepsDuringAListingCountFromTheFolderItLeadsTo() async throws {
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "-r", "pack.zip", "docs", "one.txt"]
        zip.currentDirectoryURL = a
        try zip.run()
        zip.waitUntilExit()
        let (_, panel, window) = side()
        let top = URL.archive(a.appendingPathComponent("pack.zip"))
        let docs = URL.archive(a.appendingPathComponent("pack.zip"), path: "docs")
        panel.navigate(to: top)
        try await wait("the archive is listed") { panel.directory == top }
        panel.navigate(to: docs)
        try await wait("the folder inside is listed") { panel.directory == docs }

        #expect(panel.stepInHistory(-1))
        #expect(panel.directory == docs && panel.history.index == 2 && panel.historyPosition == 1) // on its way
        #expect(panel.stepInHistory(-1)) // from the top of the archive, not from the folder still shown
        #expect(panel.directory == a && panel.history.index == 0 && panel.historyPosition == 0)
        #expect(!panel.stepInHistory(-1))
        try await Task.sleep(for: .milliseconds(300)) // the listing that was passed over changes nothing
        #expect(panel.directory == a && panel.history.index == 0)

        #expect(panel.stepInHistory(1) && panel.stepInHistory(1) && !panel.stepInHistory(1))
        #expect(panel.historyPosition == 2)
        try await wait("forward twice at once") { panel.directory == docs }
        #expect(panel.history.index == 2)

        #expect(panel.stepInHistory(-1) && panel.stepInHistory(1)) // back, and forward again before it is there
        #expect(panel.historyPosition == 2)
        try await Task.sleep(for: .milliseconds(300))
        #expect(panel.directory == docs && panel.history.index == 2 && locations(panel) == [a, top, docs])
        #expect(window.errors.isEmpty)
    }

    /// a → b → a: the first and the last entry are the same folder, and each can be chosen.
    @Test func choosingAnEarlierEntryForTheFolderThatIsShownMovesThere() throws {
        let (_, panel, _) = side()
        try cursor(panel, on: "two.txt")
        panel.navigate(to: b)
        panel.navigate(to: a)
        try cursor(panel, on: "one.txt")
        #expect(locations(panel) == [a, b, a] && panel.history.index == 2)

        panel.goToHistory(0)

        #expect(panel.history.index == 0 && panel.directory == a && locations(panel) == [a, b, a])
        #expect(panel.cursorItem?.name == "two.txt") // where it was when that entry was left
        #expect(panel.stepInHistory(1) && panel.directory == b)
        #expect(panel.stepInHistory(1) && panel.directory == a && panel.cursorItem?.name == "one.txt")
    }

    /// Two searches of one folder are two entries, each with the files that were fed for it.
    @Test func twoSearchesOfTheSameFolderEachComeBackWithTheirOwnFiles() async throws {
        let (_, panel, window) = side()
        let inA = URL.searchResults(in: a)
        func shows(_ titles: [String]) -> Bool { panel.directory == inA && panel.items.map(\.title) == [".."] + titles }
        panel.showResults([a.appendingPathComponent("one.txt"), a.appendingPathComponent("two.txt")], in: a)
        try await wait("the first results are listed") { shows(["one.txt", "two.txt"]) }
        try cursor(panel, on: "two.txt")
        panel.navigate(to: b)
        panel.showResults([a.appendingPathComponent("docs/read me.txt")], in: a)
        try await wait("the second results are listed") { shows(["docs/read me.txt"]) }
        #expect(locations(panel) == [a, inA, b, inA])

        panel.goToHistory(1)
        try await wait("the first results are back") { shows(["one.txt", "two.txt"]) }
        #expect(panel.history.index == 1 && panel.cursorItem?.title == "two.txt")
        panel.reload() // a refresh lists the same search again
        try await Task.sleep(for: .milliseconds(300))
        #expect(shows(["one.txt", "two.txt"]) && locations(panel) == [a, inA, b, inA] && panel.history.index == 1)
        panel.goToHistory(3)
        try await wait("the second results are back") { shows(["docs/read me.txt"]) }

        // Fed while results of that folder are shown, a search is a step of its own too.
        panel.showResults([a.appendingPathComponent("one.txt")], in: a)
        try await wait("the third results are listed") { shows(["one.txt"]) }
        #expect(locations(panel) == [a, inA, b, inA, inA] && panel.history.index == 4)
        #expect(panel.stepInHistory(-1))
        try await wait("back to the second results") { shows(["docs/read me.txt"]) }
        #expect(panel.history.index == 3 && window.errors.isEmpty)
    }

    /// The results fed to a tab are kept while its history leads to them, also those of an earlier search.
    @Test func searchResultsAreShownAgainOnTheWayBack() async throws {
        let (_, panel, window) = side()
        let inA = URL.searchResults(in: a), inB = URL.searchResults(in: b)
        panel.showResults([a.appendingPathComponent("two.txt"), a.appendingPathComponent("docs/read me.txt")], in: a)
        try await wait("the results are listed") { panel.directory == inA }
        try cursor(panel, on: "docs/read me.txt")
        panel.navigate(to: b)
        panel.showResults([b.appendingPathComponent("y.txt")], in: b)
        try await wait("the second results are listed") { panel.directory == inB }
        #expect(locations(panel) == [a, inA, b, inB])

        panel.goToHistory(1)
        try await wait("the first results are back") { panel.directory == inA }
        #expect(panel.items.map(\.title) == ["..", "docs/read me.txt", "two.txt"])
        #expect(panel.cursorItem?.title == "docs/read me.txt")
        panel.goToHistory(3)
        try await wait("the second results are back") { panel.directory == inB }
        #expect(panel.items.map(\.title) == ["..", "y.txt"])

        // Results that were left come back through the history only: their location alone shows the
        // folder that was searched.
        panel.goToHistory(0)
        panel.navigate(to: inA)
        #expect(panel.directory == a && window.errors.isEmpty)
    }

    @Test func aLockedTabStaysAndOpensTheEarlierFolderInANewTab() async throws {
        let (side, panel, window) = side() // the window is what opens the new tab: it has to stay
        try cursor(panel, on: "two.txt")
        panel.navigate(to: b)
        side.toggleLock()

        panel.goToHistory(0)

        try await wait("the folder opens in a new tab") { side.tabs.count == 2 }
        #expect(side.current !== panel && side.current.directory == a && side.current.cursorItem?.name == "two.txt")
        #expect(panel.isLocked && panel.directory == b)
        #expect(locations(panel) == [a, b] && panel.history.index == 1) // it has not moved, in its history either
        #expect(locations(side.current) == [a] && window.errors.isEmpty) // the new tab starts its own
    }

    @Test func aNewTabStartsItsOwnHistory() throws {
        let (side, panel, _) = side()
        panel.navigate(to: b)

        side.newTab()

        #expect(side.current !== panel && locations(side.current) == [b] && !side.current.history.canGoBack)
        #expect(locations(panel) == [a, b])
    }

    @Test func aFolderThatIsGoneGetsAMessageAndLeavesTheHistory() throws {
        let (_, panel, window) = side()
        let sub = a.appendingPathComponent("sub")
        panel.navigate(to: sub)
        panel.navigate(to: b)
        try FileManager.default.removeItem(at: sub)

        panel.goToHistory(1)

        #expect(window.errors.count == 1 && panel.directory == b)
        #expect(locations(panel) == [a, b] && panel.history.index == 1)
        panel.goToHistory(0) // the next step back leads past it
        #expect(panel.directory == a && window.errors.count == 1)
    }

    /// A step that fails must leave nothing behind: the results shown are still listed from their own
    /// files. History [a, sub (unreadable), first search of a, second search of a], the second shown.
    @Test func aFailedStepLeavesTheShownSearchResultsAsTheyAre() async throws {
        let (_, panel, window) = side()
        let inA = URL.searchResults(in: a), sub = a.appendingPathComponent("sub")
        func shows(_ titles: [String]) -> Bool { panel.directory == inA && panel.items.map(\.title) == [".."] + titles }
        panel.navigate(to: sub)
        panel.showResults([a.appendingPathComponent("one.txt")], in: a)
        try await wait("the first results are listed") { shows(["one.txt"]) }
        panel.showResults([a.appendingPathComponent("two.txt")], in: a)
        try await wait("the second results are listed") { shows(["two.txt"]) }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: sub.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sub.path) }

        #expect(panel.stepInHistory(-1)) // to the first results, still on their way …
        #expect(panel.stepInHistory(-1)) // … and on to the folder that can't be read
        #expect(window.errors.count == 1 && panel.historyPosition == 3)
        panel.reload() // as when the window gets the keyboard back from the message
        try await Task.sleep(for: .milliseconds(400))

        #expect(shows(["two.txt"]))
        #expect(locations(panel) == [a, sub, inA, inA] && panel.history.index == 3)
        #expect(panel.history.entries.map(\.files?.first?.lastPathComponent) == [nil, nil, "one.txt", "two.txt"])
    }

    /// A listing that fails ends the step that was under way: the next one counts from the folder shown.
    @Test func aFailedListingEndsTheStepUnderWay() async throws {
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "pack.zip", "one.txt"]
        zip.currentDirectoryURL = a
        try zip.run()
        zip.waitUntilExit()
        let (_, panel, window) = side()
        let top = URL.archive(a.appendingPathComponent("pack.zip"))
        panel.navigate(to: b)
        panel.navigate(to: top)
        try await wait("the archive is listed") { panel.directory == top }
        panel.navigate(to: a.appendingPathComponent("sub"))
        #expect(locations(panel) == [a, b, top, a.appendingPathComponent("sub")])
        try FileManager.default.removeItem(at: a.appendingPathComponent("pack.zip"))

        #expect(panel.stepInHistory(-1) && panel.historyPosition == 2)
        try await wait("the archive can't be listed") { window.errors.count == 1 }
        #expect(panel.historyPosition == 3 && panel.history.index == 3)
        #expect(panel.stepInHistory(-1) && panel.historyPosition == 2) // again to the archive, not past it
    }

    /// Going somewhere else while a step is under way ends the step: that folder is the newest entry.
    @Test func goingElsewhereEndsTheStepUnderWay() async throws {
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "pack.zip", "one.txt"]
        zip.currentDirectoryURL = a
        try zip.run()
        zip.waitUntilExit()
        let (_, panel, window) = side()
        let top = URL.archive(a.appendingPathComponent("pack.zip")), sub = a.appendingPathComponent("sub")
        panel.navigate(to: top)
        try await wait("the archive is listed") { panel.directory == top }
        panel.navigate(to: sub)
        panel.navigate(to: a)
        #expect(locations(panel) == [a, top, sub, a] && panel.stepInHistory(-1) && panel.stepInHistory(-1))
        #expect(panel.directory == sub && panel.history.index == 2 && panel.historyPosition == 1) // to the archive

        panel.navigate(to: b)

        #expect(panel.directory == b && panel.historyPosition == panel.history.index)
        try await Task.sleep(for: .milliseconds(300)) // the archive's listing no longer counts
        #expect(panel.directory == b && locations(panel) == [a, top, sub, b] && panel.history.index == 3)
        #expect(!panel.history.canGoForward && window.errors.isEmpty)
    }

    /// Only a folder that is gone leaves: one that is there but can't be read may be readable later.
    @Test func aFolderThatCannotBeReadGetsAMessageAndStaysInTheHistory() throws {
        let (_, panel, window) = side()
        let sub = a.appendingPathComponent("sub")
        panel.navigate(to: sub)
        panel.navigate(to: b)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: sub.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sub.path) }

        panel.goToHistory(1)

        #expect(window.errors.count == 1 && panel.directory == b)
        #expect(locations(panel) == [a, sub, b] && panel.history.index == 2 && panel.historyPosition == 2)
    }
}
