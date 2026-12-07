import Foundation
import Testing
@testable import TotalishCore

struct PanelTabsTests {
    let name = FileSortOrder.default
    let sizeDown = FileSortOrder(key: .size, ascending: false)

    func local(_ path: String) -> URL { URL(fileURLWithPath: path) }

    func restored(_ stored: String?, legacyPath: String? = nil, legacySort: String? = nil,
                  missing: Set<String> = []) -> SavedTabs {
        SavedTabs(storageValue: stored, legacyPath: legacyPath, legacySort: legacySort, fallback: "/home",
                  exists: { !missing.contains($0) })
    }

    // MARK: - Saving

    @Test func tabsSurviveSavingAndRestoring() throws {
        let saved = try #require(SavedTabs(open: [
            (local("/Users/mira/dev"), name, false),
            (local("/Users/mira/Downloads"), sizeDown, true),
            (local("/tmp"), FileSortOrder(key: .date), false),
        ], active: 1))
        let back = restored(saved.storageValue)

        #expect(back == saved)
        #expect(back.tabs.map(\.path) == ["/Users/mira/dev", "/Users/mira/Downloads", "/tmp"])
        #expect(back.tabs.map(\.sortOrder) == [name, sizeDown, FileSortOrder(key: .date)])
        #expect(back.tabs.map(\.locked) == [false, true, false])
        #expect(back.active == 1)
    }

    @Test func pathsWithSpacesAndSpecialCharactersSurvive() throws {
        let paths = ["/Users/mira/My Files", "/tmp/a \"quoted\" 'name'", "/tmp/Ünïcödé 🗂/über", "/tmp/back\\slash",
                     "/tmp/semi;colon,comma|pipe", "/tmp/line\nbreak", "/tmp/{\"path\":\"x\"}", "/"]
        let saved = try #require(SavedTabs(open: paths.map { (local($0), name, false) }, active: 7))
        let back = restored(saved.storageValue)

        #expect(back.tabs.map(\.path) == paths)
        #expect(back.active == 7)
    }

    @Test func remoteTabsAreNotSaved() throws {
        let saved = try #require(SavedTabs(open: [
            (local("/a"), name, false),
            (.remote(host: "workserver", path: "/home/mira"), sizeDown, true),
            (local("/b"), sizeDown, false),
        ], active: 2))

        #expect(saved.tabs == [SavedTab(path: "/a"), SavedTab(path: "/b", sort: sizeDown)])
        #expect(saved.active == 1)
    }

    @Test func aShownRemoteTabHandsOverToTheTabBeforeIt() {
        let remote = URL.remote(host: "workserver", path: "/srv/my files")
        let tabs = [(local("/a"), name, false), (local("/b"), name, false), (remote, name, false), (local("/c"), name, false)]

        #expect(SavedTabs(open: tabs, active: 2)?.active == 1)
        #expect(SavedTabs(open: tabs, active: 3)?.active == 2)
        // Nothing local before it: the first tab that is.
        #expect(SavedTabs(open: [(remote, name, false), (local("/c"), name, false)], active: 0)?.active == 0)
    }

    @Test func nothingIsSavedWithoutALocalTab() {
        #expect(SavedTabs(open: [(.remote(host: "workserver", path: "/"), name, false)], active: 0) == nil)
        #expect(SavedTabs(open: [], active: 0) == nil)
    }

    @Test func aTabInsideAnArchiveIsSavedAsTheFolderTheArchiveIsIn() throws {
        let inside = URL.archive(local("/Users/mira/My Files/a b.zip"), path: "docs/sub")
        let saved = try #require(SavedTabs(open: [(inside, sizeDown, true)], active: 0))

        #expect(saved.tabs == [SavedTab(path: "/Users/mira/My Files", sort: sizeDown, locked: true)])
    }

    @Test func anActiveIndexOutOfRangeIsBroughtBack() {
        let tabs = [(local("/a"), name, false), (local("/b"), name, false)]

        #expect(SavedTabs(open: tabs, active: 9)?.active == 1)
        #expect(SavedTabs(open: tabs, active: -3)?.active == 0)
    }

    // MARK: - Restoring

    @Test func theFolderAndSortOrderOfAVersionWithoutTabsBecomeTheOneTab() {
        let tabs = restored(nil, legacyPath: "/Users/mira/My Files", legacySort: "size:desc")

        #expect(tabs.tabs == [SavedTab(path: "/Users/mira/My Files", sort: sizeDown)])
        #expect(tabs.active == 0)
    }

    @Test func aFirstLaunchOpensTheFallbackFolder() {
        #expect(restored(nil).tabs == [SavedTab(path: "/home")])
    }

    @Test func aMissingOldFolderFallsBackButKeepsItsSortOrder() {
        let tabs = restored(nil, legacyPath: "/gone", legacySort: "date:asc", missing: ["/gone"])

        #expect(tabs.tabs == [SavedTab(path: "/home", sort: FileSortOrder(key: .date))])
    }

    @Test func anUnreadableOldSortOrderIsTheDefault() {
        #expect(restored(nil, legacyPath: "/a", legacySort: "colour:up").tabs == [SavedTab(path: "/a")])
    }

    @Test func storedTabsWinOverTheOldKeys() {
        let stored = SavedTabs(open: [(local("/new"), name, false)], active: 0)!.storageValue

        #expect(restored(stored, legacyPath: "/old", legacySort: "size:desc").tabs == [SavedTab(path: "/new")])
    }

    @Test func tabsWhoseFoldersAreGoneAreDropped() {
        let stored = SavedTabs(open: ["/a", "/gone 1", "/b", "/gone 2", "/c"].map { (local($0), name, false) },
                               active: 3)!.storageValue
        let tabs = restored(stored, missing: ["/gone 1", "/gone 2"])

        #expect(tabs.tabs.map(\.path) == ["/a", "/b", "/c"])
        #expect(tabs.active == 1) // "/b", the nearest tab before the one that was shown

        #expect(restored(stored, missing: ["/a"]).active == 2) // "/gone 2" is still the shown one
    }

    @Test func whenEveryStoredFolderIsGoneTheFallbackOpens() {
        let stored = SavedTabs(open: [(local("/x"), sizeDown, true)], active: 0)!.storageValue

        #expect(restored(stored, legacyPath: "/old", missing: ["/x"]) == restored(nil))
    }

    @Test(arguments: ["", "not json", "[]", "{}", "{\"tabs\":[],\"active\":0}", "{\"tabs\":\"x\",\"active\":0}"])
    func unreadableStorageCountsAsNone(_ stored: String) {
        #expect(restored(stored, legacyPath: "/old").tabs == [SavedTab(path: "/old")])
    }

    @Test func aStoredActiveIndexOutOfRangeIsBroughtBack() {
        let json = { (active: Int) in "{\"tabs\":[{\"path\":\"/a\",\"sort\":\"name:asc\",\"locked\":false},"
            + "{\"path\":\"/b\",\"sort\":\"bogus\",\"locked\":true}],\"active\":\(active)}" }

        #expect(restored(json(7)).active == 1)
        #expect(restored(json(-1)).active == 0)
        #expect(restored(json(1)).tabs[1].sortOrder == .default) // an unreadable sort order is the default
        #expect(restored(json(1)).tabs[1].locked)
    }

    @Test func aStoredTabWithoutSortOrderOrLockKeepsItsFolder() {
        let tabs = restored("{\"tabs\":[{\"path\":\"/a\"},{\"path\":\"/b\",\"locked\":true},"
            + "{\"path\":\"/c\",\"sort\":\"size:desc\",\"locked\":\"yes\"}],\"active\":2}")

        #expect(tabs.tabs == [SavedTab(path: "/a"), SavedTab(path: "/b", locked: true), SavedTab(path: "/c", sort: sizeDown)])
        #expect(tabs.active == 2)
    }

    @Test func aStoredTabThatCannotBeReadDoesNotTakeTheOthersWithIt() {
        let json = { (active: Int) in "{\"tabs\":[{\"path\":\"/a\",\"sort\":\"name:asc\",\"locked\":false},"
            + "{\"sort\":\"size:desc\",\"locked\":true},7,{\"path\":\"/my files\",\"sort\":\"size:desc\",\"locked\":true}],"
            + "\"active\":\(active)}" }

        #expect(restored(json(3), legacyPath: "/old").tabs == [SavedTab(path: "/a"), SavedTab(path: "/my files", sort: sizeDown, locked: true)])
        #expect(restored(json(3)).active == 1)
        #expect(restored(json(1)).active == 0) // the shown tab was unreadable: the one before it
    }

    @Test func aMissingActiveIndexIsTheFirstTab() {
        let tabs = restored("{\"tabs\":[{\"path\":\"/a\"},{\"path\":\"/b\"}]}")

        #expect(tabs.tabs.map(\.path) == ["/a", "/b"])
        #expect(tabs.active == 0)
    }

    @Test(arguments: ["\"1\"", "1.5", "null", "true", "[1]", "{}"])
    func aStoredActiveIndexThatIsNoWholeNumberKeepsTheTabs(_ active: String) {
        let tabs = restored("{\"tabs\":[{\"path\":\"/a\"},{\"path\":\"/b\",\"locked\":true}],\"active\":\(active)}", legacyPath: "/old")

        #expect(tabs.tabs == [SavedTab(path: "/a"), SavedTab(path: "/b", locked: true)])
        #expect(tabs.active == 0)
    }

    @Test func whenNoStoredTabCanBeReadTheFallbackOpens() {
        #expect(restored("{\"tabs\":[{\"sort\":\"name:asc\"},null],\"active\":0}", legacyPath: "/old") == restored(nil))
    }

    // MARK: - The order of the tabs

    @Test func aNewTabOpensRightOfItsOrigin() {
        #expect(TabRules.indexForNewTab(origin: 0, selected: 0) == 1)
        #expect(TabRules.indexForNewTab(origin: 2, selected: 2) == 3)
        // Opened from a tab in the background (a locked one that finished loading): right of that one.
        #expect(TabRules.indexForNewTab(origin: 0, selected: 3) == 1)
        // The origin was closed meanwhile: right of the shown tab.
        #expect(TabRules.indexForNewTab(origin: nil, selected: 1) == 2)
    }

    @Test func closingTheShownTabShowsItsRightNeighbourOrTheNewLastOne() {
        #expect(TabRules.selection(afterClosing: 0, selected: 0, remaining: 2) == 0)
        #expect(TabRules.selection(afterClosing: 1, selected: 1, remaining: 2) == 1)
        #expect(TabRules.selection(afterClosing: 2, selected: 2, remaining: 2) == 1)
        #expect(TabRules.selection(afterClosing: 1, selected: 1, remaining: 1) == 0)
    }

    @Test func closingAnotherTabKeepsTheShownOne() {
        // Tabs a b c d with c shown (2): closing a or b moves it one to the left, closing d doesn't.
        #expect(TabRules.selection(afterClosing: 0, selected: 2, remaining: 3) == 1)
        #expect(TabRules.selection(afterClosing: 1, selected: 2, remaining: 3) == 1)
        #expect(TabRules.selection(afterClosing: 3, selected: 2, remaining: 3) == 2)
    }

    @Test func steppingThroughTheTabsWrapsAround() {
        #expect(TabRules.step(from: 0, by: 1, count: 3) == 1)
        #expect(TabRules.step(from: 2, by: 1, count: 3) == 0)
        #expect(TabRules.step(from: 0, by: -1, count: 3) == 2)
        #expect(TabRules.step(from: 1, by: -1, count: 3) == 0)
        #expect(TabRules.step(from: 0, by: 1, count: 1) == 0)
        #expect(TabRules.step(from: 0, by: -1, count: 1) == 0)
        #expect(TabRules.step(from: 1, by: -7, count: 3) == 0)
    }

    // MARK: - Locked tabs

    @Test func aLockedTabOpensAnotherFolderInANewTab() {
        #expect(TabRules.opensNewTab(locked: true, from: local("/Users/mira"), to: local("/Users/mira/dev")))
        #expect(TabRules.opensNewTab(locked: true, from: local("/Users/mira/dev"), to: local("/Users/mira")))
        #expect(TabRules.opensNewTab(locked: true, from: local("/a/my files"), to: local("/a/my  files")))
        #expect(TabRules.opensNewTab(locked: true, from: local("/a/B"), to: local("/a/b")))
    }

    @Test func anUnlockedTabNeverDoes() {
        #expect(!TabRules.opensNewTab(locked: false, from: local("/a"), to: local("/b")))
        #expect(!TabRules.opensNewTab(locked: false, from: local("/a"), to: local("/a")))
    }

    @Test func refreshingALockedTabStaysInIt() {
        #expect(!TabRules.opensNewTab(locked: true, from: local("/a/my files"), to: local("/a/my files")))
        // The same folder, written differently.
        #expect(!TabRules.opensNewTab(locked: true, from: local("/a/b"), to: URL(fileURLWithPath: "/a/b/", isDirectory: true)))
        #expect(!TabRules.opensNewTab(locked: true, from: local("/a/b"), to: local("/a/./x/../b")))
        #expect(!TabRules.opensNewTab(locked: true, from: local("/"), to: local("/")))
    }

    @Test func lockedRemoteTabs() {
        let home = URL.remote(host: "workserver", path: "/home/mira/my files")

        #expect(!TabRules.opensNewTab(locked: true, from: home, to: .remote(host: "workserver", path: "/home/mira/my files")))
        #expect(!TabRules.opensNewTab(locked: true, from: home, to: .remote(host: "workserver", path: "/home/mira/my files/")))
        #expect(TabRules.opensNewTab(locked: true, from: home, to: .remote(host: "workserver", path: "/home/mira")))
        // The same path on another machine, or on this Mac, is another folder.
        #expect(TabRules.opensNewTab(locked: true, from: home, to: .remote(host: "linuxpc", path: "/home/mira/my files")))
        #expect(TabRules.opensNewTab(locked: true, from: home, to: local("/home/mira/my files")))
    }

    @Test func lockedTabsAndArchives() {
        let file = local("/Users/mira/a b.zip")
        let top = URL.archive(file), docs = URL.archive(file, path: "docs")

        #expect(!TabRules.opensNewTab(locked: true, from: docs, to: .archive(file, path: "docs")))
        #expect(TabRules.opensNewTab(locked: true, from: top, to: docs))
        #expect(TabRules.opensNewTab(locked: true, from: docs, to: top))
        // Entering the archive from its folder, and leaving it again.
        #expect(TabRules.opensNewTab(locked: true, from: local("/Users/mira"), to: top))
        #expect(TabRules.opensNewTab(locked: true, from: top, to: local("/Users/mira")))
        // A folder in the archive named like the path beside it is not that folder.
        #expect(TabRules.opensNewTab(locked: true, from: .archive(local("/a/b.zip"), path: "c"),
                                     to: .archive(local("/a/b.zip/c"))))
    }
}
