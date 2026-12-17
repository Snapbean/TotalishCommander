import Foundation
import Testing
@testable import TotalishCore

struct FolderHistoryTests {
    let a = URL(fileURLWithPath: "/Users/mira/a")
    let b = URL.remote(host: "workserver", path: "/home/mira")
    let c = URL.archive(URL(fileURLWithPath: "/Users/mira/a/pack.zip"), path: "docs")
    let d = URL.searchResults(in: URL(fileURLWithPath: "/Users/mira/a"))

    /// A history that went through `locations` in order, leaving each with the cursor on "left <n>".
    func history(_ locations: [URL]) -> FolderHistory {
        var history = FolderHistory()
        for (n, location) in locations.enumerated() { history.visit(location, leaving: "left \(n - 1)") }
        return history
    }

    @Test func startsEmptyAndTakesTheFirstFolderAsItsOnlyEntry() {
        var history = FolderHistory()
        #expect(history.entries.isEmpty && !history.canGoBack && !history.canGoForward)
        #expect(history.index(stepping: -1) == nil && history.index(stepping: 1) == nil)

        history.visit(a, leaving: "nothing was left")
        #expect(history.entries == [.init(location: a)])
        #expect(history.index == 0 && !history.canGoBack && !history.canGoForward)
    }

    @Test func everyKindOfLocationIsAnEntryWithTheCursorItWasLeftOn() {
        let history = history([a, b, c, d])
        #expect(history.entries.map(\.location) == [a, b, c, d])
        #expect(history.entries.map(\.cursor) == ["left 0", "left 1", "left 2", nil])
        #expect(history.index == 3 && history.canGoBack && !history.canGoForward)
    }

    @Test func steppingMovesThroughTheEntriesAndRemembersTheCursorOfTheOneLeft() {
        var history = history([a, b, c])
        #expect(history.index(stepping: -1) == 1 && history.index(stepping: 1) == nil)

        history.move(to: 1, leaving: "in c")
        #expect(history.index == 1 && history.canGoBack && history.canGoForward)
        #expect(history.entries.map(\.cursor) == ["left 0", "left 1", "in c"])

        history.move(to: 0, leaving: "in b")
        #expect(history.index == 0 && !history.canGoBack && history.canGoForward)
        #expect(history.index(stepping: -1) == nil && history.index(stepping: 1) == 1)

        history.move(to: 2, leaving: "in a") // a jump, as from the history menu
        #expect(history.index == 2 && history.entries.map(\.cursor) == ["in a", "in b", "in c"])

        history.move(to: 2, leaving: "ignored") // where it already is
        history.move(to: 7, leaving: "ignored") // no such entry
        #expect(history.index == 2 && history.entries.map(\.cursor) == ["in a", "in b", "in c"])
    }

    @Test func goingSomewhereAfterSteppingBackForgetsWhatLayAhead() {
        var history = history([a, b, c])
        history.move(to: 0, leaving: "in c")

        history.visit(d, leaving: "in a")

        #expect(history.entries == [.init(location: a, cursor: "in a"), .init(location: d)])
        #expect(history.index == 1 && !history.canGoForward)
    }

    @Test func listingTheSameFolderAgainIsNoNewEntry() {
        var history = history([a, b])
        history.visit(b, leaving: "refreshed")
        #expect(history.entries == [.init(location: a, cursor: "left 0"), .init(location: b)])

        // Coming back to a folder later is one: the history is the way the tab went.
        history.visit(a, leaving: "in b")
        #expect(history.entries.map(\.location) == [a, b, a] && history.index == 2)
    }

    /// Two searches of one folder have the same location: each entry keeps the files that were fed.
    @Test func searchResultsAreAnEntryWithTheirFiles() {
        let first = [URL(fileURLWithPath: "/Users/mira/a/one.txt")]
        let second = [URL(fileURLWithPath: "/Users/mira/a/two.txt")]
        var history = FolderHistory()
        history.visit(a, leaving: nil)
        history.visit(d, files: first, leaving: "in a")
        history.visit(a, leaving: "in the first results")
        history.visit(d, files: second, leaving: "in a again")
        #expect(history.entries.map(\.location) == [a, d, a, d])
        #expect(history.entries.map(\.files) == [nil, first, nil, second])

        history.visit(d, files: second, leaving: "listed again") // a refresh of the results that are shown
        #expect(history.entries.count == 4 && history.entries[3].cursor == nil)

        // Other results fed while results of the same folder are shown are a step of their own.
        history.visit(d, files: first, leaving: "in the second results")
        #expect(history.entries.map(\.files) == [nil, first, nil, second, first] && history.index == 4)
        #expect(history.entries[3].cursor == "in the second results")

        // Forgetting the folder between two entries merges them only when they show the same files.
        history.remove(at: 2)
        #expect(history.entries.map(\.files) == [nil, first, second, first] && history.index == 3)
    }

    /// A second ⌘[ while the folder of the first is still being listed counts from that folder.
    @Test func stepsCountFromTheFolderAStepUnderWayLeadsTo() {
        let history = history([a, b, c, d])
        #expect(history.index(stepping: -1, from: 2) == 1)
        #expect(history.index(stepping: 1, from: 2) == 3)
        #expect(history.index(stepping: -1, from: 0) == nil)
        #expect(history.index(stepping: 1, from: nil) == nil && history.index(stepping: -1, from: nil) == 2)
    }

    @Test func keepsTheNewestFoldersOnly() {
        var history = FolderHistory()
        let folders = (0..<FolderHistory.limit + 5).map { URL(fileURLWithPath: "/folder \($0)") }
        folders.forEach { history.visit($0, leaving: nil) }

        #expect(history.entries.count == FolderHistory.limit)
        #expect(history.entries.first?.location == folders[5] && history.entries.last?.location == folders.last)
        #expect(history.index == FolderHistory.limit - 1)
    }

    @Test func aFolderThatIsGoneIsForgottenAndTheShownOneStays() {
        var history = history([a, b, c, d])
        history.move(to: 2, leaving: "in d")

        history.remove(at: 1) // behind the shown one
        #expect(history.entries.map(\.location) == [a, c, d] && history.index == 1)
        history.remove(at: 2) // ahead of it
        #expect(history.entries.map(\.location) == [a, c] && history.index == 1 && !history.canGoForward)

        history.remove(at: 1) // the shown one is not gone
        history.remove(at: 5)
        #expect(history.entries.map(\.location) == [a, c] && history.index == 1)
    }

    /// a → b → a with b gone would leave Back leading from a to a.
    @Test func forgettingAFolderBetweenTheSameFolderTwiceLeavesThatOnce() {
        var shownLast = history([a, b, a])
        shownLast.remove(at: 1)
        #expect(shownLast.entries == [.init(location: a)] && shownLast.index == 0) // the shown entry, cursor not yet left

        var shownFirst = history([a, b, a, c])
        shownFirst.move(to: 0, leaving: "in c")
        shownFirst.remove(at: 1)
        #expect(shownFirst.entries.map(\.location) == [a, c] && shownFirst.index == 0)
        #expect(shownFirst.entries[0].cursor == "left 0")

        var shownLater = history([a, b, a, c])
        shownLater.remove(at: 1)
        #expect(shownLater.entries.map(\.location) == [a, c] && shownLater.index == 1)
    }
}
