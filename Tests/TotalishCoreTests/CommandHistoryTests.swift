import Testing
@testable import TotalishCore

struct CommandHistoryTests {
    @Test func keepsCommandsOldestFirst() {
        var history = CommandHistory()
        history.add("ls -la")
        history.add("git status")

        #expect(history.commands == ["ls -la", "git status"])
    }

    @Test func aCommandRunTwiceInARowIsKeptOnce() {
        var history = CommandHistory()
        history.add("make")
        history.add("make")
        history.add("  make ")
        history.add("ls")
        history.add("make") // not in a row: kept again

        #expect(history.commands == ["make", "ls", "make"])
    }

    @Test func emptyCommandsCommentsAndCommandsWithALineBreakAreNotKept() {
        var history = CommandHistory()
        history.add("")
        history.add("   ")
        history.add("# only a comment")
        history.add("echo a\necho b")
        history.add("echo a\u{2028}echo b")
        history.add("echo '#' # a comment at the end is fine")

        #expect(history.commands == ["echo '#' # a comment at the end is fine"])
    }

    @Test func theOldestCommandsAreDroppedBeyondTheLimit() {
        var history = CommandHistory()
        for number in 1...CommandHistory.limit + 3 { history.add("echo \(number)") }

        #expect(history.commands.count == CommandHistory.limit)
        #expect(history.commands.first == "echo 4")
        #expect(history.commands.last == "echo \(CommandHistory.limit + 3)")
    }

    @Test func textRoundTripKeepsOrderSpacesQuotesAndUmlauts() {
        var history = CommandHistory()
        history.add("mv 'My File.txt' \"Über uns.txt\"")
        history.add("grep -r  'a\\tb' . | wc -l")

        #expect(history.text.hasSuffix("mv 'My File.txt' \"Über uns.txt\"\ngrep -r  'a\\tb' . | wc -l\n"))
        #expect(CommandHistory(text: history.text) == history)
    }

    @Test func textOfAnEmptyHistoryIsOnlyTheHeader() {
        let text = CommandHistory().text

        #expect(text.split(separator: "\n").allSatisfy { $0.hasPrefix("#") })
        #expect(CommandHistory(text: text).commands.isEmpty)
    }

    @Test func aHandEditedFileIsReadLeniently() {
        let history = CommandHistory(text: "# note\n\n  ls  \r\nls\n\tmake test\n#gone\n")

        #expect(history.commands == ["ls", "make test"])
    }

    @Test func aFileLongerThanTheLimitKeepsItsNewestCommands() {
        let text = (1...CommandHistory.limit + 1).map { "echo \($0)" }.joined(separator: "\n")

        #expect(CommandHistory(text: text).commands.first == "echo 2")
    }

    // MARK: - ↑ / ↓

    private func history(_ commands: String...) -> CommandHistory {
        var history = CommandHistory()
        commands.forEach { history.add($0) }
        return history
    }

    @Test func olderStepsBackFromTheNewestAndStopsAtTheOldest() {
        var recall = CommandRecall(history("one", "two", "three"), draft: "")

        #expect(!recall.isBrowsing)
        #expect(recall.older() == "three")
        #expect(recall.isBrowsing)
        #expect(recall.older() == "two")
        #expect(recall.older() == "one")
        #expect(recall.older() == nil)
        #expect(recall.newer() == "two") // still at the oldest
    }

    @Test func newerPastTheNewestReturnsToTheDraft() {
        var recall = CommandRecall(history("one", "two"), draft: "git st")

        #expect(recall.older() == "two")
        #expect(recall.older() == "one")
        #expect(recall.newer() == "two")
        #expect(recall.newer() == "git st")
        #expect(!recall.isBrowsing)
        #expect(recall.newer() == nil)
        #expect(recall.older() == "two") // and ↑ starts over
    }

    @Test func newerDoesNothingBeforeTheFirstOlder() {
        var recall = CommandRecall(history("one"), draft: "typed")

        #expect(recall.newer() == nil)
        #expect(!recall.isBrowsing)
    }

    @Test func anEmptyHistoryHasNothingToRecall() {
        var recall = CommandRecall(CommandHistory(), draft: "typed")

        #expect(recall.older() == nil)
        #expect(recall.newer() == nil)
        #expect(!recall.isBrowsing)
    }
}
