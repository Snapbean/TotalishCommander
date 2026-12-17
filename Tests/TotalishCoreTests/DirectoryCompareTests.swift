import Foundation
import Testing
@testable import TotalishCore

private typealias Entry = DirectoryCompare.Entry

private let localLeft = URL(fileURLWithPath: "/data/left"), localRight = URL(fileURLWithPath: "/data/right")
private let remoteRight = URL.remote(host: "workserver", path: "/srv/my data")
/// A full minute two days ago: recent enough for an SFTP listing to show its time, not just its day.
private let noon = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 3600).rounded(.down) * 3600 - 172_800)

/// A listing entry below `root`: "sub/a.txt". A trailing "/" makes it a folder.
private func item(_ root: URL, _ path: String, size: Int64 = 1, at date: Date? = noon, dateOnly: Bool = false) -> FileItem {
    let isDirectory = path.hasSuffix("/")
    let url = root.child(isDirectory ? String(path.dropLast()) : path)
    return FileItem(url: url, name: url.lastPathComponent, isDirectory: isDirectory, isHidden: false,
                    size: isDirectory ? 0 : size, modified: date, isDateOnly: dateOnly)
}

/// Compares a local left listing with a right one, given as paths with size and date.
private func compare(_ left: [FileItem], _ right: [FileItem], right rightRoot: URL = localRight,
                     includeHidden: Bool = true) -> [Entry] {
    try! DirectoryCompare.compare(left: left, in: localLeft, right: right, in: rightRoot, includeHidden: includeHidden)
}

/// Carries out `plan` as if the folders had been compared just now.
private func perform(_ plan: DirectoryCompare.Plan, progress: TransferProgress = TransferProgress()) -> [TransferError] {
    DirectoryCompare.perform(plan, compared: Date(), progress: progress)
}

private func summary(_ entries: [Entry]) -> [String] { entries.map { "\($0.path): \($0.difference)" } }

// MARK: - Classification

@Test func classifiesEveryKindOfDifference() {
    let entries = compare(
        [item(localLeft, "same.txt"), item(localLeft, "only left.txt"), item(localLeft, "newer left.txt", at: noon + 60),
         item(localLeft, "newer right.txt"), item(localLeft, "other size.txt", size: 5)],
        [item(localRight, "same.txt"), item(localRight, "only right.txt"), item(localRight, "newer left.txt"),
         item(localRight, "newer right.txt", at: noon + 60), item(localRight, "other size.txt", size: 6)])
    #expect(summary(entries) == [
        "newer left.txt: newerLeft", "newer right.txt: newerRight", "only left.txt: onlyLeft",
        "only right.txt: onlyRight", "other size.txt: different",
    ])
    #expect(entries[2].left != nil && entries[2].right == nil)
    #expect(entries[2].rightURL == localRight.child("only left.txt"))
    #expect(entries[3].leftURL == localLeft.child("only right.txt"))
}

@Test func emptyAndIdenticalListingsHaveNoDifferences() {
    #expect(compare([], []).isEmpty)
    let both = ["a.txt", "sub/", "sub/b.txt"]
    #expect(compare(both.map { item(localLeft, $0) }, both.map { item(localRight, $0) }).isEmpty)
    #expect(summary(compare([item(localLeft, "a.txt")], [])) == ["a.txt: onlyLeft"])
    #expect(summary(compare([], [item(localRight, "a.txt")])) == ["a.txt: onlyRight"])
}

@Test func looksIntoFoldersThatExistOnBothSides() {
    let entries = compare(
        [item(localLeft, "sub/"), item(localLeft, "sub/deep/"), item(localLeft, "sub/deep/a.txt", at: noon + 5),
         item(localLeft, "sub/only.txt")],
        [item(localRight, "sub/"), item(localRight, "sub/deep/"), item(localRight, "sub/deep/a.txt")])
    #expect(summary(entries) == ["sub/deep/a.txt: newerLeft", "sub/only.txt: onlyLeft"])
    #expect(entries[0].leftURL == localLeft.child("sub/deep/a.txt"))
    #expect(entries[0].rightURL == localRight.child("sub/deep/a.txt"))
}

/// A folder missing on the other side is one entry: copying or deleting it takes all it holds.
@Test func aFolderOnOneSideOnlyStandsForItsContent() {
    let entries = compare(
        [item(localLeft, "new/"), item(localLeft, "new/a.txt", size: 10), item(localLeft, "new/sub/"),
         item(localLeft, "new/sub/b.txt", size: 32), item(localLeft, "empty/")],
        [])
    #expect(summary(entries) == ["empty: onlyLeft", "new: onlyLeft"])
    #expect(entries[1].leftSize == 42 && entries[1].rightSize == 0 && entries[0].leftSize == 0)
    #expect(entries[1].contents.map(\.name) == ["a.txt", "sub", "b.txt"] && entries[0].contents.isEmpty)
}

@Test func aFileAgainstAFolderIsDifferentAndCannotBeCopied() {
    let entries = compare([item(localLeft, "thing")], [item(localRight, "thing/"), item(localRight, "thing/inner.txt")])
    #expect(summary(entries) == ["thing: different"])
    #expect(!entries[0].allows(.copyToRight) && !entries[0].allows(.copyToLeft) && !entries[0].allows(.delete))
    #expect(entries[0].allows(.skip))
}

@Test func namesWithSpacesAndSpecialCharactersAreMatchedExactly() {
    let names = ["sp ace 'q' & co.txt", "st*r?.txt", "semi;colon.txt", "quote\".txt", "ünïcode.txt", " lead.txt"]
    #expect(compare(names.map { item(localLeft, $0) }, names.map { item(remoteRight, $0) }, right: remoteRight).isEmpty)
    // Nothing is a pattern: "st*r?.txt" is not "star1.txt", and case counts.
    let entries = compare([item(localLeft, "st*r?.txt"), item(localLeft, "A.txt")],
                          [item(localRight, "star1.txt"), item(localRight, "a.txt")])
    #expect(summary(entries) == ["a.txt: onlyRight", "A.txt: onlyLeft", "st*r?.txt: onlyLeft", "star1.txt: onlyRight"]
        || summary(entries) == ["A.txt: onlyLeft", "a.txt: onlyRight", "st*r?.txt: onlyLeft", "star1.txt: onlyRight"])
    // The same name composed differently (macOS vs Linux) is the same name.
    #expect(compare([item(localLeft, "u\u{308}ber.txt")], [item(remoteRight, "\u{FC}ber.txt")], right: remoteRight).isEmpty)
}

@Test func hiddenNamesAreLeftOutOnRequest() {
    let left = [item(localLeft, ".git/"), item(localLeft, ".git/config"), item(localLeft, "a.txt"),
                item(localLeft, "sub/"), item(localLeft, "sub/.DS_Store")]
    let right = [item(localRight, "a.txt"), item(localRight, "sub/")]
    #expect(summary(compare(left, right)) == [".git: onlyLeft", "sub/.DS_Store: onlyLeft"])
    #expect(compare(left, right, includeHidden: false).isEmpty)
}

@Test func remotePathsAndRootFolders() throws {
    let entries = compare([item(localLeft, "sub/"), item(localLeft, "sub/a b.txt")],
                          [item(remoteRight, "sub/"), item(remoteRight, "other.txt")], right: remoteRight)
    #expect(summary(entries) == ["other.txt: onlyRight", "sub/a b.txt: onlyLeft"])
    #expect(entries[0].leftURL == localLeft.child("other.txt"))
    #expect(entries[1].rightURL.displayPath == "workserver:/srv/my data/sub/a b.txt")

    // Both sides remote, one of them at the root of its machine.
    let root = URL.remote(host: "other", path: "/")
    let remote = try DirectoryCompare.compare(left: [item(root, "etc/"), item(root, "etc/hosts", size: 2)], in: root,
                                          right: [item(remoteRight, "etc/"), item(remoteRight, "etc/hosts", size: 3)],
                                          in: remoteRight)
    #expect(summary(remote) == ["etc/hosts: different"])
    #expect(remote[0].leftURL.displayPath == "other:/etc/hosts")
}

// MARK: - Dates

/// FAT and exFAT keep dates in steps of two seconds: a copy there must not look older than its original.
@Test func localDatesWithinTwoSecondsAreTheSame() {
    func difference(_ seconds: TimeInterval, size: Int64 = 1) -> DirectoryCompare.Difference? {
        DirectoryCompare.difference(item(localLeft, "a", size: size, at: noon + seconds), item(localRight, "a"))
    }
    #expect(difference(0.4) == nil && difference(2) == nil && difference(-2) == nil)
    #expect(difference(2.5) == .newerLeft)
    #expect(difference(-2.5) == .newerRight)
    #expect(difference(1, size: 2) == .different)
}

/// An SFTP listing shows minutes: a file uploaded at 12:00:59 is listed as 12:00 and must not look older.
@Test func remoteDatesAreComparedToTheMinute() {
    func difference(_ seconds: TimeInterval, size: Int64 = 1) -> DirectoryCompare.Difference? {
        DirectoryCompare.difference(item(localLeft, "a", size: size, at: noon + seconds), item(remoteRight, "a"))
    }
    #expect(difference(59) == nil)
    #expect(difference(60) == .newerLeft)
    #expect(difference(-1) == .newerRight) // 11:59:59 is a minute earlier
    #expect(difference(59, size: 2) == .different)
    // The remote side on the left.
    #expect(DirectoryCompare.difference(item(remoteRight, "a"), item(localLeft, "a", at: noon + 59)) == nil)
}

/// Old remote files are listed with their day only.
@Test func dateOnlyListingsAreComparedToTheDay() {
    let day = Calendar.current.startOfDay(for: noon)
    let listed = item(remoteRight, "a", at: day, dateOnly: true)
    #expect(DirectoryCompare.difference(item(localLeft, "a", at: day + 80_000), listed) == nil)
    #expect(DirectoryCompare.difference(item(localLeft, "a", at: day + 90_000), listed) == .newerLeft)
    #expect(DirectoryCompare.difference(item(localLeft, "a", at: day - 1), listed) == .newerRight)
}

@Test func unknownDatesLeaveTheSizeToDecide() {
    #expect(DirectoryCompare.difference(item(localLeft, "a", at: nil), item(localRight, "a")) == nil)
    #expect(DirectoryCompare.difference(item(localLeft, "a", size: 2, at: nil), item(localRight, "a")) == .different)
}

// MARK: - Directions and the plan

@Test func defaultDirectionsNeverDelete() {
    let entries = compare(
        [item(localLeft, "l.txt"), item(localLeft, "nl.txt", at: noon + 60), item(localLeft, "nr.txt"),
         item(localLeft, "d.txt", size: 2)],
        [item(localRight, "r.txt"), item(localRight, "nl.txt"), item(localRight, "nr.txt", at: noon + 60),
         item(localRight, "d.txt", size: 3)])
    #expect(entries.map(\.path) == ["d.txt", "l.txt", "nl.txt", "nr.txt", "r.txt"])
    #expect(entries.map { $0.defaultAction(.both) } == [.skip, .copyToRight, .copyToRight, .copyToLeft, .copyToLeft])
    #expect(entries.map { $0.defaultAction(.leftToRight) } == [.skip, .copyToRight, .copyToRight, .skip, .skip])
    #expect(entries.map { $0.defaultAction(.rightToLeft) } == [.skip, .skip, .skip, .copyToLeft, .copyToLeft])
    for mode in DirectoryCompare.Mode.allCases {
        let plan = DirectoryCompare.plan(entries, actions: entries.map { $0.defaultAction(mode) })
        #expect(plan.deletes.isEmpty)
        #expect(entries.allSatisfy { $0.allows($0.defaultAction(mode)) })
    }
}

@Test func thePlanFollowsTheChosenActions() {
    let entries = compare(
        [item(localLeft, "l.txt"), item(localLeft, "nl.txt", at: noon + 60), item(localLeft, "gone/"),
         item(localLeft, "gone/x.txt")],
        [item(remoteRight, "r 'x'.txt"), item(remoteRight, "nl.txt")], right: remoteRight)
    #expect(entries.map(\.path) == ["gone", "l.txt", "nl.txt", "r 'x'.txt"])

    // Overridden: the newer left file is replaced by the older right one, two entries are deleted.
    let plan = DirectoryCompare.plan(entries, actions: [.delete, .copyToRight, .copyToLeft, .delete])
    #expect(plan.copies.map(\.source.url) == [localLeft.child("l.txt"), remoteRight.child("nl.txt")])
    #expect(plan.copies.map(\.target) == [remoteRight.child("l.txt"), localLeft.child("nl.txt")])
    #expect(plan.copies[0].existing == nil && plan.copies[1].existing?.url == localLeft.child("nl.txt"))
    #expect(plan.deletes.map(\.item.url) == [localLeft.child("gone"), remoteRight.child("r 'x'.txt")])

    #expect(DirectoryCompare.plan(entries, actions: entries.map { _ in .skip }).isEmpty)
    #expect(DirectoryCompare.plan([], actions: []).isEmpty)
    // What an entry doesn't allow is not done: no copy from the side where it is missing, no delete of a pair.
    #expect(DirectoryCompare.plan(entries, actions: [.copyToLeft, .copyToLeft, .delete, .copyToRight]).isEmpty)
}

// MARK: - On disk

private func setDate(_ url: URL, _ date: Date) throws {
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
}

private func defaults(_ entries: [Entry]) -> DirectoryCompare.Plan {
    DirectoryCompare.plan(entries, actions: entries.map { $0.defaultAction(.both) })
}

@Test func synchronizesTwoLocalFoldersBothWays() throws {
    let s = try Sandbox()
    let left = try s.dir("left"), right = try s.dir("right")
    try s.file("left/only left.txt", "L"); try s.file("left/sub/deep/sp ace 'q' & co.txt", "Q")
    try s.file("right/only right.txt", "R"); try s.file("right/new folder/inner.txt", "I")
    try setDate(s.file("left/newer left.txt", "new"), noon + 100); try setDate(s.file("right/newer left.txt", "old"), noon)
    try setDate(s.file("left/newer right.txt", "old"), noon); try setDate(s.file("right/newer right.txt", "newer"), noon + 100)
    try setDate(s.file("left/same.txt", "S"), noon); try setDate(s.file("right/same.txt", "S"), noon)
    try setDate(s.file("left/other size.txt", "12"), noon); try setDate(s.file("right/other size.txt", "123"), noon)
    try s.file("left/sub/.hidden", "H")

    let entries = try DirectoryCompare.compare(left, right, includeHidden: false)
    #expect(summary(entries) == [
        "new folder: onlyRight", "newer left.txt: newerLeft", "newer right.txt: newerRight", "only left.txt: onlyLeft",
        "only right.txt: onlyRight", "other size.txt: different", "sub: onlyLeft",
    ])
    let errors = perform(defaults(entries))
    #expect(errors.isEmpty, "\(errors)")
    #expect(s.read("right/only left.txt") == "L" && s.read("right/sub/deep/sp ace 'q' & co.txt") == "Q")
    #expect(s.read("left/only right.txt") == "R" && s.read("left/new folder/inner.txt") == "I")
    #expect(s.read("right/newer left.txt") == "new" && s.read("left/newer right.txt") == "newer")
    #expect(s.read("left/other size.txt") == "12" && s.read("right/other size.txt") == "123") // skipped by default
    // Copies keep their date, so only the skipped entry is left.
    #expect(summary(try DirectoryCompare.compare(left, right, includeHidden: true)) == ["other size.txt: different"])
}

@Test func oneWayLeavesTheOtherSideAlone() throws {
    let s = try Sandbox()
    let left = try s.dir("left"), right = try s.dir("right")
    try s.file("left/l.txt", "L"); try s.file("right/r.txt", "R")
    try setDate(s.file("left/n.txt", "old"), noon); try setDate(s.file("right/n.txt", "newer"), noon + 100)
    let entries = try DirectoryCompare.compare(left, right, includeHidden: true)
    let errors = perform(DirectoryCompare.plan(entries, actions: entries.map { $0.defaultAction(.leftToRight) }))
    #expect(errors.isEmpty, "\(errors)")
    #expect(s.read("right/l.txt") == "L" && s.read("right/r.txt") == "R" && s.read("right/n.txt") == "newer")
    #expect(!s.exists("left/r.txt") && s.read("left/n.txt") == "old")
}

/// The preview is what was agreed to: a target that changed since is not overwritten.
@Test func aTargetThatChangedSinceTheComparisonIsKept() throws {
    let s = try Sandbox()
    let left = try s.dir("left"), right = try s.dir("right")
    try setDate(s.file("left/a.txt", "new"), noon + 100); try setDate(s.file("right/a.txt", "old"), noon)
    try s.file("left/b.txt", "B")
    let plan = defaults(try DirectoryCompare.compare(left, right, includeHidden: true))
    try s.file("right/a.txt", "edited meanwhile"); try s.file("right/b.txt", "appeared meanwhile")
    let errors = perform(plan)
    #expect(errors.count == 2, "\(errors)")
    #expect(s.read("right/a.txt") == "edited meanwhile" && s.read("right/b.txt") == "appeared meanwhile")
}

// MARK: - What the comparison must not get wrong

/// Stands in for the Trash, so that deleting local scratch files leaves nothing in the real one.
private let trash: URL = {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tc-tests-trash-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    FileOperations.trashFolder.withLock { $0 = folder }
    return folder
}()

/// The panels open a link to a folder as the folder, but ⇧F2 compares it as the link, like ⌃S does.
@Test func aLinkToAFolderIsComparedAsTheLink() throws {
    let s = try Sandbox()
    let left = try s.dir("left"), right = try s.dir("right")
    try s.file("elsewhere/x.txt")
    try FileManager.default.createSymbolicLink(at: left.appendingPathComponent("docs"),
                                               withDestinationURL: s.root.appendingPathComponent("elsewhere"))
    try s.file("right/docs/x.txt")
    let walked = summary(try DirectoryCompare.compare(left, right, includeHidden: true))
    let listed = summary(try DirectoryCompare.compare(left: DirectoryLister.list(left, showHidden: true), in: left,
                                                      right: DirectoryLister.list(right, showHidden: true), in: right))
    #expect(walked.first == "docs: different")
    #expect(listed == walked)
}

/// A folder reached through a symlink lists its files under their real paths: they must still be
/// found, not taken for missing (which would offer everything on the other side for deletion).
@Test func aFolderReachedThroughASymlinkIsNotTakenForEmpty() throws {
    let s = try Sandbox()
    let right = try s.dir("right")
    for side in ["real/left", "right"] {
        try setDate(s.file(side + "/b.txt", "B"), noon); try setDate(s.file(side + "/sub/a.txt", "A"), noon)
    }
    try s.file("real/left/sub/only left.txt", "L")
    let fm = FileManager.default
    try fm.createSymbolicLink(at: s.root.appendingPathComponent("link"), withDestinationURL: s.root.appendingPathComponent("real"))
    try fm.createSymbolicLink(at: s.root.appendingPathComponent("left link"),
                              withDestinationURL: s.root.appendingPathComponent("real/left"))

    // A symlink further up the path, and the folder itself being one.
    let left = s.root.appendingPathComponent("link/left")
    for left in [left, s.root.appendingPathComponent("left link")] {
        #expect(summary(try DirectoryCompare.compare(left, right, includeHidden: true)) == ["sub/only left.txt: onlyLeft"])
    }
    // What the panels list (⇧F2): the same names, nothing to mark.
    let shown = try DirectoryCompare.compare(left: DirectoryLister.list(left, showHidden: true), in: left,
                                             right: DirectoryLister.list(right, showHidden: true), in: right)
    #expect(shown.isEmpty, "\(summary(shown))")
    let entries = try DirectoryCompare.compare(left, right, includeHidden: true)
    #expect(perform(defaults(entries)).isEmpty)
    #expect(s.read("right/sub/only left.txt") == "L")

    // A listing that is not below its root is refused rather than taken for an empty folder.
    #expect(throws: (any Error).self) {
        try DirectoryCompare.compare(left: [item(localRight, "a.txt")], in: localLeft, right: [], in: localRight)
    }
}

/// A subfolder that can't be read is not an empty one: its counterpart's files would look one-sided.
@Test func anUnreadableFolderFailsTheComparison() throws {
    let s = try Sandbox()
    let left = try s.dir("left"), right = try s.dir("right")
    try setDate(s.file("left/sub/x.txt", "X"), noon); try setDate(s.file("right/sub/x.txt", "X"), noon)
    let locked = left.appendingPathComponent("sub").path
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }
    for (a, b) in [(left, right), (right, left)] {
        do {
            let entries = try DirectoryCompare.compare(a, b, includeHidden: true)
            Issue.record("compared an unreadable folder: \(summary(entries))")
        } catch {
            #expect(error.localizedDescription.contains("left/sub"), "\(error.localizedDescription)")
        }
    }
}

@Test func foldersInsideEachOtherCannotBeCompared() throws {
    let s = try Sandbox()
    let left = try s.dir("left"), right = try s.dir("right"), inner = try s.dir("left/inner")
    let link = s.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: left)
    #expect(DirectoryCompare.canCompare(left, right))
    #expect(!DirectoryCompare.canCompare(left, left) && !DirectoryCompare.canCompare(left, inner))
    #expect(!DirectoryCompare.canCompare(inner, left))
    // The same folder, or one inside the other, by another path.
    #expect(!DirectoryCompare.canCompare(link, left) && !DirectoryCompare.canCompare(left, link))
    #expect(!DirectoryCompare.canCompare(link, inner) && !DirectoryCompare.canCompare(link.appendingPathComponent("inner"), left))
    #expect(DirectoryCompare.canCompare(link, right))
    // "/data/left2" is not inside "/data/left".
    #expect(DirectoryCompare.canCompare(localLeft, URL(fileURLWithPath: "/data/left2")))
    #expect(!DirectoryCompare.canCompare(remoteRight, remoteRight.child("sub")))
    #expect(DirectoryCompare.canCompare(remoteRight, URL.remote(host: "other", path: "/srv/my data/sub")))
    #expect(DirectoryCompare.canCompare(localLeft, .remote(host: "workserver", path: "/data/left/sub")))
}

/// Whether a comparison of `left` and `right` in a cancelled task stops with a cancellation.
private func cancelledComparisonStops(_ left: URL, _ right: URL) async -> Bool {
    await Task.detached {
        withUnsafeCurrentTask { $0?.cancel() }
        do {
            _ = try DirectoryCompare.compare(left, right, includeHidden: true)
            return false
        } catch {
            return error is CancellationError
        }
    }.value
}

@Test func aCancelledComparisonStops() async throws {
    let s = try Sandbox()
    let left = try s.dir("left"), right = try s.dir("right")
    try s.file("left/a.txt"); try s.file("right/b.txt")
    #expect(await cancelledComparisonStops(left, right))
    #expect(try DirectoryCompare.compare(left, right, includeHidden: true).count == 2)
}

/// A folder set to delete in which, after the comparison, a file was added and another edited, both
/// deep inside: those two stay, with the folders around them. The rest of what the preview showed goes,
/// and so does a folder that is still as it was. `right` says where the right side is reached.
private func checkAFolderDeleteKeepsWhatChanged(_ s: Sandbox, right side: (URL) -> URL) throws {
    _ = trash
    let left = try s.dir("left"), right = try s.dir("right")
    for path in ["orphan/top.txt", "orphan/.hidden", "orphan/sub/x.txt", "orphan/sub/deep/edited.txt",
                 "orphan/emptied/z.txt", "whole/a.txt", "whole/sub/b.txt"] {
        try setDate(s.file("right/" + path, "old"), noon)
    }
    let entries = try DirectoryCompare.compare(left, side(right), includeHidden: false)
    #expect(summary(entries) == ["orphan: onlyRight", "whole: onlyRight"])
    #expect(entries[0].contents.count == 8 && entries[0].rightSize == 15)
    let plan = DirectoryCompare.plan(entries, actions: [.delete, .delete])

    try s.file("right/orphan/sub/deep/added.txt", "precious")
    try s.file("right/orphan/sub/deep/edited.txt", "edited meanwhile")
    let errors = perform(plan)
    #expect(errors.count == 2, "\(errors)")
    #expect(errors.map(\.message).sorted().map { String($0.split(separator: "/").last!) }
        == ["added.txt appeared after the comparison, kept.", "edited.txt changed after the comparison, kept."])
    #expect(s.read("right/orphan/sub/deep/added.txt") == "precious")
    #expect(s.read("right/orphan/sub/deep/edited.txt") == "edited meanwhile")
    for gone in ["orphan/top.txt", "orphan/.hidden", "orphan/sub/x.txt", "orphan/emptied", "whole"] {
        #expect(!s.exists("right/" + gone), "\(gone) is still there")
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: left.path).isEmpty)
}

@Test func aLocalFolderDeleteKeepsWhatChangedAfterTheComparison() throws {
    try checkAFolderDeleteKeepsWhatChanged(try Sandbox()) { $0 }
}

// MARK: - Over SFTP

/// Local ↔ remote and remote ↔ remote with the real sftp client, against a local sftp-server process
/// instead of ssh (`SFTP.loopbackUsers`): "remote" paths are folders of the sandbox.
@Suite final class DirectoryCompareLoopbackTests {
    init() {
        SFTP.loopbackUsers.withLock { $0 += 1 }
    }

    deinit {
        SFTP.loopbackUsers.withLock { $0 -= 1 }
    }

    private func remote(_ url: URL) -> URL { .remote(host: SFTP.loopbackHost, path: url.path) }

    @Test func synchronizesLocalWithRemote() throws {
        let s = try Sandbox()
        let left = try s.dir("left"), right = try s.dir("right")
        try remoteScenario(s)
        try check(s, left, remote(right))
    }

    @Test func synchronizesRemoteWithLocal() throws {
        let s = try Sandbox()
        let left = try s.dir("left"), right = try s.dir("right")
        try remoteScenario(s)
        try check(s, remote(left), right)
    }

    @Test func synchronizesRemoteWithRemote() throws {
        let s = try Sandbox()
        let left = try s.dir("left"), right = try s.dir("right")
        try remoteScenario(s)
        try check(s, remote(left), remote(right))
    }

    /// Deletes happen only where chosen, and only to what the comparison saw.
    @Test func deletesOnlyWhatWasChosenAndUnchanged() throws {
        let s = try Sandbox()
        let left = try s.dir("left"), right = try s.dir("right")
        try s.file("right/orphan 'a' & b.txt", "A"); try s.file("right/orphan folder/x.txt", "X")
        try s.file("right/changed.txt", "C"); try s.file("right/keep.txt", "K"); try s.file("right/grown/y.txt", "Y")
        for name in ["orphan 'a' & b.txt", "orphan folder/x.txt", "orphan folder", "changed.txt", "keep.txt",
                     "grown/y.txt", "grown"] {
            try setDate(right.appendingPathComponent(name), noon)
        }
        let entries = try DirectoryCompare.compare(left, remote(right), includeHidden: true)
        #expect(entries.map(\.path) == ["changed.txt", "grown", "keep.txt", "orphan 'a' & b.txt", "orphan folder"])

        // By default everything would be copied to the left; nothing is deleted.
        #expect(defaults(entries).deletes.isEmpty && defaults(entries).copies.count == 5)

        let plan = DirectoryCompare.plan(entries, actions: [.delete, .delete, .skip, .delete, .delete])
        try s.file("right/changed.txt", "changed meanwhile"); try s.file("right/grown/added meanwhile.txt", "new")
        let errors = perform(plan)
        #expect(errors.count == 2, "\(errors)")
        #expect(!s.exists("right/orphan 'a' & b.txt") && !s.exists("right/orphan folder"))
        #expect(s.read("right/changed.txt") == "changed meanwhile" && s.read("right/grown/added meanwhile.txt") == "new")
        #expect(!s.exists("right/grown/y.txt")) // what the preview showed of the folder is gone
        #expect(s.read("right/keep.txt") == "K")
        #expect(try FileManager.default.contentsOfDirectory(atPath: left.path).isEmpty)
    }

    @Test func aRemoteFolderDeleteKeepsWhatChangedAfterTheComparison() throws {
        try checkAFolderDeleteKeepsWhatChanged(try Sandbox(), right: remote)
    }

    /// A link is removed as the link it is: the folder it points at, outside the compared folders,
    /// keeps its files. With F8 and with a synchronization, at the top and inside a deleted folder.
    @Test func deletingARemoteLinkToAFolderLeavesTheFolderAlone() throws {
        let s = try Sandbox()
        let left = try s.dir("left"), right = try s.dir("right")
        try s.file("outside/precious.txt", "P"); try s.file("outside/deep/also.txt", "A")
        try setDate(s.file("right/folder/f.txt"), noon); try s.file("right/f8 folder/f.txt")
        for name in ["link", "folder/inner link", "f8 link", "f8 folder/inner link"] {
            let link = right.appendingPathComponent(name)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: s.root.appendingPathComponent("outside"))
            var times = [timeval](repeating: timeval(tv_sec: Int(noon.timeIntervalSince1970), tv_usec: 0), count: 2)
            #expect(lutimes(link.path, &times) == 0)
        }
        let f8 = Transfers.delete([remote(right).child("f8 link"), remote(right).child("f8 folder")])
        #expect(f8.isEmpty, "\(f8)")

        let entries = try DirectoryCompare.compare(left, remote(right), includeHidden: true)
        #expect(summary(entries) == ["folder: onlyRight", "link: onlyRight"])
        let errors = perform(DirectoryCompare.plan(entries, actions: [.delete, .delete]))
        #expect(errors.isEmpty, "\(errors)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: right.path).isEmpty)
        #expect(s.read("outside/precious.txt") == "P" && s.read("outside/deep/also.txt") == "A")
    }

    /// A remote listing shows minutes: a file modified around the time of the comparison could change
    /// again without its listed date moving, so it is neither overwritten nor deleted.
    @Test func aRemoteFileTooFreshToTellIsKept() throws {
        let s = try Sandbox()
        let left = try s.dir("left"), right = try s.dir("right")
        try setDate(s.file("left/a.txt", "mine"), noon)
        try s.file("right/a.txt", "written just now"); try s.file("right/orphan.txt", "also just now")
        try s.file("right/folder/inner.txt", "and this")
        let entries = try DirectoryCompare.compare(left, remote(right), includeHidden: true)
        #expect(summary(entries) == ["a.txt: newerRight", "folder: onlyRight", "orphan.txt: onlyRight"])
        let errors = perform(DirectoryCompare.plan(entries, actions: [.copyToRight, .delete, .delete]))
        #expect(errors.count == 3 && errors.allSatisfy { $0.message.contains("too recently") }, "\(errors)")
        #expect(s.read("right/a.txt") == "written just now" && s.read("right/orphan.txt") == "also just now")
        #expect(s.read("right/folder/inner.txt") == "and this")
        // The same files on this Mac have exact dates: nothing holds a local delete back.
        _ = trash
        let local = try DirectoryCompare.compare(left, right, includeHidden: true)
        #expect(perform(DirectoryCompare.plan(local, actions: [.skip, .delete, .delete])).isEmpty)
        #expect(!s.exists("right/orphan.txt") && !s.exists("right/folder"))
    }

    @Test func aCancelledRemoteComparisonStops() async throws {
        let s = try Sandbox()
        let left = try s.dir("left"), right = try s.dir("right")
        try s.file("right/b.txt")
        #expect(await cancelledComparisonStops(remote(left), remote(right)))
    }

    @Test func aCancelledSynchronizationDeletesNothing() throws {
        let s = try Sandbox()
        let left = try s.dir("left"), right = try s.dir("right")
        try s.file("right/orphan.txt", "A")
        let entries = try DirectoryCompare.compare(left, remote(right), includeHidden: true)
        let progress = TransferProgress()
        progress.cancel()
        let errors = perform(DirectoryCompare.plan(entries, actions: [.delete]), progress: progress)
        #expect(errors.isEmpty, "\(errors)")
        #expect(s.read("right/orphan.txt") == "A")
    }

    private func remoteScenario(_ s: Sandbox) throws {
        try s.file("left/only left.txt", "L"); try s.file("left/sub/deep/sp ace 'q' & co.txt", "Q")
        try s.file("left/sub/ünïcode \"x\".txt", "U")
        try s.file("right/only right.txt", "R"); try s.file("right/sub/r.txt", "RR")
        // An hour apart: the listing of the remote side shows minutes.
        try setDate(s.file("left/newer left.txt", "new"), noon + 3600); try setDate(s.file("right/newer left.txt", "old"), noon)
        try setDate(s.file("left/newer right.txt", "old"), noon); try setDate(s.file("right/newer right.txt", "newer"), noon + 3600)
        // The same minute, another second: no difference with a remote side.
        try setDate(s.file("left/same.txt", "S"), noon + 7); try setDate(s.file("right/same.txt", "S"), noon + 42)
    }

    private func check(_ s: Sandbox, _ left: URL, _ right: URL) throws {
        try DirectoryCompareTests.checkSynchronization(s, left, right)
    }
}

enum DirectoryCompareTests {
    /// Compares the two folders of `remoteScenario`-like content, synchronizes both ways and expects
    /// them to be in line afterwards. `read` gets at the files wherever they are.
    static func checkSynchronization(_ s: Sandbox, _ left: URL, _ right: URL) throws {
        let entries = try DirectoryCompare.compare(left, right, includeHidden: true)
        #expect(summary(entries) == [
            "newer left.txt: newerLeft", "newer right.txt: newerRight", "only left.txt: onlyLeft",
            "only right.txt: onlyRight", "sub/deep: onlyLeft", "sub/r.txt: onlyRight", "sub/ünïcode \"x\".txt: onlyLeft",
        ])
        let progress = TransferProgress()
        let errors = perform(defaults(entries), progress: progress)
        #expect(errors.isEmpty, "\(errors)")
        #expect(progress.snapshot.totalBytes > 0 && progress.snapshot.doneBytes == progress.snapshot.totalBytes)
        #expect(s.read("right/only left.txt") == "L" && s.read("right/sub/deep/sp ace 'q' & co.txt") == "Q")
        #expect(s.read("right/sub/ünïcode \"x\".txt") == "U")
        #expect(s.read("left/only right.txt") == "R" && s.read("left/sub/r.txt") == "RR")
        #expect(s.read("right/newer left.txt") == "new" && s.read("left/newer right.txt") == "newer")
        #expect(s.read("left/same.txt") == "S" && s.read("right/same.txt") == "S")
        #expect(try DirectoryCompare.compare(left, right, includeHidden: true).isEmpty)
    }
}

/// Local ↔ remote against a real machine. Opt-in like `remoteRoundTrip`:
/// `TC_REMOTE_TEST_HOST=workserver swift test --filter remoteCompareAndSync`
@Test(.enabled(if: ProcessInfo.processInfo.environment["TC_REMOTE_TEST_HOST"] != nil))
func remoteCompareAndSync() throws {
    let host = ProcessInfo.processInfo.environment["TC_REMOTE_TEST_HOST"]!
    let base = ProcessInfo.processInfo.environment["TC_REMOTE_TEST_DIR"] ?? "/tmp"
    let s = try Sandbox()
    let left = try s.dir("left")
    let remoteRoot = URL.remote(host: host, path: "\(base)/tc-sync-\(UUID().uuidString)")
    try SFTP.makeDirectory(remoteRoot)
    defer { try? SFTP.remove(remoteRoot, isDirectory: true) }

    // Seed the remote side from a local folder, with dates an hour apart from the left ones.
    try s.file("seed/only right.txt", "R"); try s.file("seed/sub/r 'x' & y.txt", "RR")
    try setDate(s.file("seed/newer left.txt", "old"), noon); try setDate(s.file("seed/newer right.txt", "newer"), noon + 3600)
    try setDate(s.file("seed/same.txt", "S"), noon + 42); try setDate(s.file("seed/orphan.txt", "O"), noon)
    let seed = try FileManager.default.contentsOfDirectory(at: s.root.appendingPathComponent("seed"), includingPropertiesForKeys: nil)
    #expect(Transfers.transfer(.copy, plan: try Transfers.plan(sources: seed, destination: remoteRoot), policy: .skip).isEmpty)

    try s.file("left/only left.txt", "L"); try s.file("left/sub/deep/sp ace.txt", "Q")
    try setDate(s.file("left/newer left.txt", "new"), noon + 3600); try setDate(s.file("left/newer right.txt", "old"), noon)
    try setDate(s.file("left/same.txt", "S"), noon + 7)

    let entries = try DirectoryCompare.compare(left, remoteRoot, includeHidden: true)
    #expect(summary(entries) == [
        "newer left.txt: newerLeft", "newer right.txt: newerRight", "only left.txt: onlyLeft", "only right.txt: onlyRight",
        "orphan.txt: onlyRight", "sub/deep: onlyLeft", "sub/r 'x' & y.txt: onlyRight",
    ])
    // Defaults, except that the orphan is deleted on the remote side.
    var actions = entries.map { $0.defaultAction(.both) }
    #expect(!actions.contains(.delete))
    actions[4] = .delete
    let errors = perform(DirectoryCompare.plan(entries, actions: actions))
    #expect(errors.isEmpty, "\(errors)")
    #expect(s.read("left/only right.txt") == "R" && s.read("left/sub/r 'x' & y.txt") == "RR")
    #expect(s.read("left/newer right.txt") == "newer" && !s.exists("left/orphan.txt"))
    let remoteNames = try SFTP.listTree(remoteRoot).map { $0.url.remotePath.dropFirst(remoteRoot.remotePath.count + 1) }.sorted()
    #expect(remoteNames == ["newer left.txt", "newer right.txt", "only left.txt", "only right.txt", "same.txt", "sub",
                            "sub/deep", "sub/deep/sp ace.txt", "sub/r 'x' & y.txt"])
    #expect(try SFTP.item(at: remoteRoot.child("newer left.txt"))?.size == 3)
    #expect(try DirectoryCompare.compare(left, remoteRoot, includeHidden: true).isEmpty)
}

/// "/" and a combining mark after it are one Character, yet the "/" still separates.
@Test func aNameStartingWithACombiningMarkIsComparedInItsFolder() {
    let entries = compare([item(localLeft, "\u{301}top.txt"), item(localLeft, "docs/"), item(localLeft, "docs/\u{301}readme.txt")],
                          [item(localRight, "docs/")])
    #expect(summary(entries) == ["docs/\u{301}readme.txt: onlyLeft", "\u{301}top.txt: onlyLeft"])
    #expect(!DirectoryCompare.canCompare(localLeft, localLeft.child("\u{301}inside")))
}
