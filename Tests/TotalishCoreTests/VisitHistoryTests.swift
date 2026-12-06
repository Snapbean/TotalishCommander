import Foundation
import Testing
@testable import TotalishCore

struct VisitHistoryTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func matchesPartsOfThePathInOrder() {
        var history = VisitHistory()
        history.add("/Users/mira/dev/TotalishCommander", now: now)
        history.add("/Users/mira/Downloads", now: now)
        history.add("workserver:/home/mira/dev", now: now)

        #expect(history.matches("tot", now: now) == ["/Users/mira/dev/TotalishCommander"])
        #expect(history.matches("dev total", now: now) == ["/Users/mira/dev/TotalishCommander"])
        #expect(history.matches("total dev", now: now).isEmpty)
        #expect(history.matches("work dev", now: now) == ["workserver:/home/mira/dev"])
        #expect(history.matches("dev/tot", now: now) == ["/Users/mira/dev/TotalishCommander"])
        #expect(history.matches("", now: now).count == 3)
    }

    @Test func lastKeywordMustHitTheLastComponent() {
        var history = VisitHistory()
        history.add("/Users/mira/dev/TotalishCommander", now: now)
        history.add("/Users/mira/dev", now: now)

        #expect(history.matches("dev", now: now) == ["/Users/mira/dev"])
        #expect(history.matches("mira", now: now).isEmpty)
    }

    @Test func ranksByVisitCount() {
        var history = VisitHistory()
        history.add("/a/project", now: now)
        for _ in 0..<3 { history.add("/b/project", now: now) }

        #expect(history.matches("proj", now: now) == ["/b/project", "/a/project"])
    }

    @Test func recentVisitsOutrankOlderFrequentOnes() {
        var history = VisitHistory()
        // 3 visits two weeks ago score 3/4; 1 visit just now scores 4.
        for _ in 0..<3 { history.add("/old/project", now: now.addingTimeInterval(-14 * 86400)) }
        history.add("/new/project", now: now)

        #expect(history.matches("proj", now: now) == ["/new/project", "/old/project"])
    }

    @Test func agingForgetsRarelyVisitedFolders() {
        var history = VisitHistory()
        history.add("/once", now: now)
        for _ in 0..<Int(VisitHistory.maxTotalRank) { history.add("/often", now: now) }

        #expect(history.matches("", now: now) == ["/often"])
    }

    @Test func removeForgetsAFolder() {
        var history = VisitHistory()
        history.add("/a", now: now)
        history.add("/b", now: now)
        history.remove("/a")

        #expect(history.matches("", now: now) == ["/b"])
    }

    @Test func textRoundTripKeepsRanksDatesAndPathsWithSpaces() {
        var history = VisitHistory()
        for _ in 0..<3 { history.add("/Users/mira/My Folder", now: now.addingTimeInterval(-14 * 86400)) }
        history.add("workserver:/home/mira", now: now)

        #expect(history.text.split(separator: "\n").suffix(2) == [
            "3\t2027-01-01T08:00:00Z\t/Users/mira/My Folder",
            "1\t2027-01-15T08:00:00Z\tworkserver:/home/mira",
        ])
        let restored = VisitHistory(text: history.text)
        #expect(restored.text == history.text)
        #expect(restored.matches("", now: now) == ["workserver:/home/mira", "/Users/mira/My Folder"])
    }

    @Test func readsHandEditedTextAndSkipsBadLines() {
        let history = VisitHistory(text: """
        # a comment

        5   2027-01-15T07:30:00Z   /Users/mira/dev
        not a line
        2 yesterday /bad/date
        1.5 2027-01-15T07:00:00Z /tmp
        """)

        #expect(history.matches("", now: now) == ["/Users/mira/dev", "/tmp"])
    }
}
