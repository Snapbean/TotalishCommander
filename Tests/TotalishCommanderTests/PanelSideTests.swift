import AppKit
import Foundation
import Testing
@testable import TotalishCommander
@testable import TotalishCore

/// Stands in for the window: counts what a panel reports and opens the tabs a locked one asks for.
@MainActor
final class FakeWindow: PanelControllerDelegate {
    var side: PanelSide!
    var began = 0, ended = 0, errors: [String] = []
    var drops: [(sources: [URL], destination: URL, move: Bool)] = []

    func panelDidBecomeActive(_ panel: PanelController) {}
    func panelRequestsSwitch(_ panel: PanelController) {}
    func panelRequestsDelete(_ panel: PanelController) {}
    func panelDidChangeDirectory(_ panel: PanelController) { side.refresh() }
    func panelDidChangeSort(_ panel: PanelController) {}
    func panelCursorDidMove(_ panel: PanelController) {}
    func panelRequestsOpenRemoteFile(_ panel: PanelController, _ item: FileItem) {}
    func panelRequestsNewTab(_ panel: PanelController, at url: URL, focus: String?) {
        side.open(url, focus: focus, from: panel)
    }
    func panel(_ panel: PanelController, dropped sources: [URL], from source: PanelController?, into destination: URL,
               move: Bool) {
        drops.append((sources, destination, move))
    }
    func beginActivity(_ description: String) -> UUID {
        began += 1
        return UUID()
    }
    func endActivity(_ id: UUID) { ended += 1 }
    func showError(_ message: String) { errors.append(message) }
    func showAccessDenied(_ folder: URL, error: Error) { errors.append("denied: \(folder.path)") }
}

/// The tabs of one panel side, driven without a window. Folders are scratch ones under the temporary directory.
@MainActor
struct PanelSideTests {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tc-tabs-\(UUID().uuidString)").resolvingSymlinksInPath()
        for folder in ["my files/sub folder", "other"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try Data("a".utf8).write(to: root.appendingPathComponent("my files/a b.txt"))
        try Data("not a zip".utf8).write(to: root.appendingPathComponent("my files/broken.zip"))
    }

    /// A side with one tab per folder (paths below `root`), the first one shown and listed.
    func side(_ folders: [String] = ["my files"]) -> (PanelSide, FakeWindow) {
        let side = PanelSide(SavedTabs(open: folders.map { (root.appendingPathComponent($0), .default, false) }, active: 0)!)
        let window = FakeWindow()
        window.side = side
        side.tabs.forEach { $0.delegate = window }
        _ = side.view
        side.current.navigate(to: side.current.directory)
        return (side, window)
    }

    func wait(_ what: Comment, until done: () -> Bool) async throws {
        for _ in 0..<100 where !done() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(done(), what)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    // MARK: - Opening, closing, switching

    @Test func aNewTabShowsTheSameFolderRightOfItsOrigin() {
        defer { cleanUp() }
        let (side, _) = side(["my files", "other"])
        let first = side.current
        first.table.moveCursor(to: 2)
        let name = first.cursorItem?.name

        side.newTab()

        #expect(side.tabs.count == 3)
        #expect(side.selected == 1)
        #expect(side.tabs[0] === first)
        #expect(side.current.directory == first.directory)
        #expect(side.current.cursorItem?.name == name)
        #expect(side.tabs[2].directory.lastPathComponent == "other")
    }

    @Test func eachTabKeepsItsFolderCursorMarksAndSortOrder() {
        defer { cleanUp() }
        let (side, _) = side()
        let first = side.current
        first.markAll()
        first.table.moveCursor(to: 1)
        side.newTab()
        side.current.sort(by: .size)
        side.current.navigate(to: root.appendingPathComponent("my files/sub folder"))

        side.step(1) // around the end, back to the first

        #expect(side.current === first)
        #expect(first.directory.lastPathComponent == "my files")
        #expect(first.marked.count == 3)
        #expect(first.table.selectedRow == 1)
        #expect(first.sortOrder == .default)
        #expect(side.tabs[1].directory.lastPathComponent == "sub folder")
        #expect(side.tabs[1].sortOrder.key == .size)
        #expect(side.tabs[1].marked.isEmpty)
    }

    @Test func closingTabsKeepsTheRightOneShown() {
        defer { cleanUp() }
        let (side, _) = side(["my files", "other", "my files/sub folder"])
        let (first, second, third) = (side.tabs[0], side.tabs[1], side.tabs[2])
        side.select(1, focus: false)

        side.close(0) // a tab left of the shown one
        #expect(side.current === second)
        side.close(0) // the shown one
        #expect(side.current === third)
        #expect(side.tabs.count == 1)
        #expect(first.delegate == nil)
    }

    @Test func aTabRestoredAtLaunchIsListedWhenItIsFirstShown() {
        defer { cleanUp() }
        let (side, _) = side(["my files", "other", "my files/sub folder"])
        #expect(!side.tabs[1].isListed)

        side.select(1, focus: false)

        #expect(side.current.isListed)
        #expect(side.current.items.map(\.name) == [".."])
        #expect(!side.tabs[2].isListed)
    }

    // MARK: - Folder sizes

    @Test func closingATabThatCalculatesFolderSizesEndsItsActivity() async throws {
        defer { cleanUp() }
        let (side, window) = side()
        side.newTab()
        #expect(window.began == window.ended) // opening the tab is done
        side.current.calculateSizes(of: [root.appendingPathComponent("my files/sub folder")], alert: false)
        #expect(side.current.isSizing)
        #expect(window.began == window.ended + 1)

        side.close(1)

        try await wait("the activity ends") { window.ended == window.began }
    }

    @Test func comingBackToATabDoesNotStartItsFolderSizesOver() async throws {
        defer { cleanUp() }
        let (side, window) = side()
        let first = side.current
        let folder = root.appendingPathComponent("my files/sub folder")
        first.calculateSizes(of: [folder], alert: false)
        side.newTab()
        let began = window.began

        side.select(0, focus: false)

        #expect(window.began == began) // a refresh would have cancelled the calculation and begun another
        #expect(first.isSizing)
        try await wait("the size arrives") { first.folderSizes[folder] != nil }
        #expect(window.began == began && window.ended == began)
    }

    // MARK: - Locked tabs

    @Test func aLockedTabOpensAFolderInANewTabAndStays() {
        defer { cleanUp() }
        let (side, window) = side(["my files", "other"])
        let locked = side.current
        side.toggleLock()

        locked.navigate(to: root.appendingPathComponent("my files/sub folder"))

        #expect(side.tabs.count == 3)
        #expect(side.selected == 1)
        #expect(side.current.directory.lastPathComponent == "sub folder")
        #expect(!side.current.isLocked)
        #expect(locked.directory.lastPathComponent == "my files")
        #expect(locked.isLocked)
        #expect(window.began == window.ended)

        locked.reload() // a refresh stays in the tab
        #expect(side.tabs.count == 3)
    }

    @Test func aFolderThatCannotBeListedGetsAMessageAndNoTab() {
        defer { cleanUp() }
        let (side, window) = side()
        side.toggleLock()

        side.current.navigate(to: root.appendingPathComponent("my files/gone"))

        #expect(side.tabs.count == 1)
        #expect(window.errors.count == 1)
        #expect(window.began == window.ended)
    }

    /// Like the OneDrive link in the home folder: Enter goes into the folder, not to Finder, and the
    /// panel stays below the link, so ".." leads back to where the link is.
    @Test func enterOnASymlinkToAFolderOpensTheFolderInThePanel() throws {
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("other/inner"), withIntermediateDirectories: true)
        let link = root.appendingPathComponent("my files/to other")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("other"))
        let (side, _) = side()
        let panel = side.current
        func enter(_ name: String) throws {
            panel.table.moveCursor(to: try #require(panel.items.firstIndex { $0.name == name }))
            panel.tableOpenCurrent(panel.table)
        }

        try enter("to other")
        #expect(panel.directory.path == link.path)
        try enter("inner")
        #expect(panel.directory.path == link.appendingPathComponent("inner").path)
    }

    @Test func anArchiveThatCannotBeReadGetsAMessageAndNoTabHoweverOftenItIsTried() async throws {
        defer { cleanUp() }
        let (side, window) = side()
        side.toggleLock()
        let archive = URL.archive(root.appendingPathComponent("my files/broken.zip"))

        for attempt in 1...2 {
            side.current.navigate(to: archive)
            #expect(side.tabs.count == 1) // nothing is shown, or saved, before the listing has arrived
            try await wait("the archive is given up") { window.errors.count == attempt }
        }

        #expect(side.tabs.count == 1)
        #expect(side.current.isLocked)
        #expect(side.saved?.tabs.map(\.path) == [root.appendingPathComponent("my files").path])
        #expect(window.began == window.ended)
    }

    /// An archive is listed in the background, like a remote folder: its tab arrives a moment later.
    private func archive() throws -> URL {
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "good.zip", "a b.txt"]
        zip.currentDirectoryURL = root.appendingPathComponent("my files")
        try zip.run()
        zip.waitUntilExit()
        return .archive(root.appendingPathComponent("my files/good.zip"))
    }

    @Test func askingTwiceWhileAFolderIsBeingListedOpensOneTab() async throws {
        defer { cleanUp() }
        let (side, window) = side()
        side.toggleLock()
        let archive = try archive()

        side.current.navigate(to: archive)
        side.current.navigate(to: archive) // Return, pressed again before the tab is there
        try await wait("the tab arrives") { side.tabs.count > 1 && window.began == window.ended }
        #expect(side.tabs.map(\.directory) == [root.appendingPathComponent("my files"), archive])
        #expect(window.began == 1)

        side.select(0, focus: false)
        side.current.navigate(to: archive) // asked again once it is open: another tab, as before
        try await wait("the second tab arrives") { side.tabs.count == 3 }
    }

    @Test func aTabThatArrivesLeavesTheTabTheUserWentToMeanwhile() async throws {
        defer { cleanUp() }
        let (side, window) = side(["other", "my files", "other"]) // the window opens the tabs: it has to stay
        side.select(1, focus: false)
        side.toggleLock()
        let archive = try archive()

        for (goTo, shownAfter) in [(0, 0), (3, 4)] { // a tab left of where the new one goes, and one right of it
            side.select(1, focus: false)
            let count = side.tabs.count
            side.current.navigate(to: archive)
            side.select(goTo, focus: false)
            let chosen = side.current
            try await wait("the tab arrives") { side.tabs.count == count + 1 }
            #expect(side.tabs[2].directory == archive)
            #expect(side.selected == shownAfter && side.current === chosen)
            #expect(chosen.view.superview != nil && side.tabs[2].view.superview == nil)
        }
        #expect(window.errors.isEmpty && window.began == window.ended)
    }

    // MARK: - The strip

    @Test func manyTabsStayReadableAndDoNotWidenThePanel() {
        defer { cleanUp() }
        let (side, _) = side()
        let width = side.view.fittingSize.width
        for _ in 0..<29 { side.newTab() }
        side.view.frame = NSRect(x: 0, y: 0, width: 346, height: 400)
        side.view.layoutSubtreeIfNeeded()

        #expect(side.tabs.count == 30)
        #expect(side.view.fittingSize.width == width)
        let items = side.view.subviews[0].subviews.compactMap { $0 as? NSScrollView }[0].documentView!.subviews
        #expect(items.count == 30)
        #expect(items.allSatisfy { $0.frame.width >= TabStrip.minimumTabWidth })
    }

    @Test func aSingleTabHasItsStripButNoCloseButton() {
        defer { cleanUp() }
        let (side, _) = side()
        let strip = side.view.subviews[0]
        let tabs = { strip.subviews.compactMap { $0 as? NSScrollView }[0].documentView!.subviews.compactMap { $0 as? TabItem } }

        #expect(!strip.isHidden)
        #expect(strip.frame.height == 26 || strip.fittingSize.height == 26)
        #expect(tabs().map(\.close.isHidden) == [true])

        side.newTab()
        #expect(tabs().map(\.close.isHidden) == [false, false])
        #expect(tabs().map { $0.close.accessibilityLabel() } == ["Close tab my files", "Close tab my files"])
    }
}
