import Testing
@testable import TotalishCore

struct FavoritesTests {
    @Test func keepsFoldersInTheOrderTheyWereAdded() {
        var favorites = Favorites()
        favorites.add("/Users/mira/dev")
        favorites.add("workserver:/home/mira")
        favorites.add("/Users/mira/Downloads")

        #expect(favorites.paths == ["/Users/mira/dev", "workserver:/home/mira", "/Users/mira/Downloads"])
        #expect(favorites.contains("workserver:/home/mira"))
        #expect(!favorites.contains("/Users/mira"))
    }

    @Test func addingAFavoriteAgainKeepsItsPlace() {
        var favorites = Favorites()
        favorites.add("/a")
        favorites.add("/b")
        favorites.add("/a")
        favorites.add("")

        #expect(favorites.paths == ["/a", "/b"])
    }

    @Test func removeForgetsAFolder() {
        var favorites = Favorites()
        favorites.add("/a")
        favorites.add("/b")
        favorites.remove("/a")
        favorites.remove("/not-there")

        #expect(favorites.paths == ["/b"])
    }

    @Test func textRoundTripKeepsOrderRemoteFoldersAndPathsWithSpaces() {
        var favorites = Favorites()
        favorites.add("/Users/mira/My Folder")
        favorites.add("workserver:/home/mira")

        #expect(favorites.text.split(separator: "\n").suffix(2) == ["/Users/mira/My Folder", "workserver:/home/mira"])
        #expect(Favorites(text: favorites.text) == favorites)
    }

    @Test func readsHandEditedTextAndSkipsCommentsEmptyLinesAndDuplicates() {
        let favorites = Favorites(text: """
        # a comment

          /Users/mira/dev
        workserver:/home/mira
        /Users/mira/dev
        """)

        #expect(favorites.paths == ["/Users/mira/dev", "workserver:/home/mira"])
    }
}
