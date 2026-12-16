import Foundation
import Testing
@testable import TotalishCore

@Test func parsesDuTotals() {
    // Kilobytes in, bytes out.
    #expect(FolderSize.parseDu("12\t.\n") == 12_288)
    #expect(FolderSize.parseDu("0\t.\n") == 0)
    #expect(FolderSize.parseDu("4096    .") == 4_194_304) // spaces instead of the tab, no line end
    #expect(FolderSize.parseDu("7\t.\r\n") == 7_168)
    // Unreadable subfolders: du complains, exits with 1 and still prints the total (GNU, then BSD wording).
    #expect(FolderSize.parseDu("du: cannot read directory './secret': Permission denied\n20\t.\n") == 20_480)
    #expect(FolderSize.parseDu("du: ./secret: Permission denied\n20\t.\n") == 20_480)
}

@Test func duOutputWithoutATotalIsNoSize() {
    #expect(FolderSize.parseDu("") == nil)
    #expect(FolderSize.parseDu("\n\n") == nil)
    // The folder is gone, there is no du, or the machine runs Windows.
    #expect(FolderSize.parseDu("sh: 1: cd: can't cd to /tmp/gone\n") == nil)
    #expect(FolderSize.parseDu("fish: Unknown command: du\n") == nil)
    #expect(FolderSize.parseDu("'du' is not recognized as an internal or external command,\r\noperable program or batch file.\r\n") == nil)
    // Only the folder itself counts, and only a whole line.
    #expect(FolderSize.parseDu("12\t./sub\n") == nil)
    #expect(FolderSize.parseDu("12\t..\n") == nil)
    #expect(FolderSize.parseDu("-12\t.\n") == nil)
    #expect(FolderSize.parseDu("1.5\t.\n") == nil)
    #expect(FolderSize.parseDu("12K\t.\n") == nil)
    // A file name with a line break in an error message can't pose as the total.
    #expect(FolderSize.parseDu("du: ./x\n999\t.: Permission denied\n") == nil)
    #expect(FolderSize.parseDu("du: cannot read directory './x\n999\t.': Permission denied\n5\t.\n") == 5_120)
    // Too large for Int64 once in bytes.
    #expect(FolderSize.parseDu("9223372036854775807\t.\n") == nil)
    #expect(FolderSize.parseDu("99999999999999999999999\t.\n") == nil)
}

/// What `du` says about a local folder, through the same command line and parser as for a remote one.
private func du(_ folder: URL) throws -> Int64? {
    FolderSize.parseDu(try Shell.run(FolderSize.duCommand, in: folder).output)
}

@Test func measuresALocalFolderLikeDu() throws {
    let s = try Sandbox()
    let big = String(repeating: "x", count: 300_000)
    try s.file("data/a.bin", big)
    try s.file("data/sub/deeper/b.bin", big)
    try s.file("data/.hidden", "h")
    try s.file(#"data/sp ace 'q' "d" $HOME & ü文🎉/c.txt"#, "c")
    let data = s.root.appendingPathComponent("data")

    let size = try FolderSize.measure(data)
    // Allocated blocks: at least the bytes written, rounded up per file.
    #expect(size >= 600_002)
    #expect(size % 512 == 0)
    #expect(try du(data) == size)

    // A subfolder with an awkward name, measured on its own.
    let awkward = data.appendingPathComponent(#"sp ace 'q' "d" $HOME & ü文🎉"#)
    #expect(try FolderSize.measure(awkward) == du(awkward))
    #expect(try FolderSize.measure(awkward) > 0)
}

/// The panel lists a link to a folder as a folder, so its size is that of the folder it points at.
@Test func aFolderThatIsASymlinkIsMeasuredWhereItPoints() throws {
    let s = try Sandbox()
    try s.file("real/a.bin", String(repeating: "x", count: 300_000))
    let real = s.root.appendingPathComponent("real"), link = s.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    #expect(try FolderSize.measure(link) == FolderSize.measure(real))
    #expect(try FolderSize.measure(link) >= 300_000)
}

@Test func emptyFolderHasNoSizeAndLinksAreNotFollowed() throws {
    let s = try Sandbox()
    let empty = try s.dir("empty")
    #expect(try FolderSize.measure(empty) == 0)

    try s.file("outside/huge.bin", String(repeating: "x", count: 300_000))
    let linked = try s.dir("linked")
    try FileManager.default.createSymbolicLink(at: linked.appendingPathComponent("to-outside"),
                                               withDestinationURL: s.root.appendingPathComponent("outside"))
    #expect(try FolderSize.measure(linked) < 100_000)
}

@Test func missingFolderCannotBeMeasured() throws {
    let s = try Sandbox()
    #expect(throws: (any Error).self) { try FolderSize.measure(s.root.appendingPathComponent("gone")) }
}

@Test func cancelledMeasurementThrows() throws {
    let s = try Sandbox()
    try s.file("data/a.txt")
    let progress = TransferProgress()
    progress.cancel()
    #expect(throws: TransferCancelled.self) { try FolderSize.measure(s.root.appendingPathComponent("data"), progress: progress) }
}

@Test func unreadableSubfolderIsLeftOutAndUnreadableFolderFails() throws {
    let s = try Sandbox()
    let big = String(repeating: "x", count: 300_000)
    try s.file("data/open/a.bin", big)
    try s.file("data/locked/b.bin", big)
    let data = s.root.appendingPathComponent("data"), locked = data.appendingPathComponent("locked")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

    let size = try FolderSize.measure(data)
    #expect(size >= 300_000 && size < 600_000)
    #expect(try du(data) == size) // du leaves it out as well, and its complaint doesn't get in the way
    #expect(throws: (any Error).self) { try FolderSize.measure(locked) }
}

@Test func cancellingStopsAWalkUnderWay() {
    // A tree that takes seconds to walk; nothing in it is opened.
    let progress = TransferProgress()
    // On a thread of its own: the shared queues can be busy for seconds while other tests wait on them.
    Thread.detachNewThread {
        Thread.sleep(forTimeInterval: 0.05)
        progress.cancel()
    }
    let start = Date()
    #expect(throws: TransferCancelled.self) { try FolderSize.measure(URL(fileURLWithPath: "/System/Library"), progress: progress) }
    #expect(Date().timeIntervalSince(start) < 3)
}

@Test func sortsFoldersByTheirCalculatedSize() {
    func item(_ name: String, dir: Bool = false, size: Int64 = 0) -> FileItem {
        FileItem(url: URL(fileURLWithPath: "/x/\(name)"), name: name, isDirectory: dir, isHidden: false, size: size, modified: nil)
    }
    let parent = FileItem(url: URL(fileURLWithPath: "/"), name: "..", isDirectory: true, isHidden: false,
                          size: 0, modified: nil, isParentLink: true)
    let items = [item("small.txt", size: 10), item("big.txt", size: 300), item("b dir", dir: true), item("a dir", dir: true),
                 item("unknown", dir: true), item("another", dir: true), item("empty", dir: true), parent]
    let sizes = [items[2].url: Int64(5_000), items[3].url: 70, items[6].url: 0,
                 URL.remote(host: "workserver", path: "/x/unknown"): 9_999] // another machine's folder: not this one

    // Largest first: folders stay above the files; the ones not calculated come last.
    #expect(FileSortOrder(key: .size, ascending: false).sorted(items, folderSizes: sizes).map(\.name)
            == ["..", "b dir", "a dir", "empty", "unknown", "another", "big.txt", "small.txt"])
    #expect(FileSortOrder(key: .size).sorted(items, folderSizes: sizes).map(\.name)
            == ["..", "another", "unknown", "empty", "a dir", "b dir", "small.txt", "big.txt"])
    // Without sizes folders are in name order, as before.
    #expect(FileSortOrder(key: .size, ascending: false).sorted(items).map(\.name)
            == ["..", "unknown", "empty", "b dir", "another", "a dir", "big.txt", "small.txt"])
    // Other keys ignore the sizes.
    #expect(FileSortOrder(key: .name).sorted(items, folderSizes: sizes).map(\.name)
            == ["..", "a dir", "another", "b dir", "empty", "unknown", "big.txt", "small.txt"])
}

/// `du` on a real machine. Opt-in like `remoteRoundTrip` (same environment variables).
@Test(.enabled(if: ProcessInfo.processInfo.environment["TC_REMOTE_TEST_HOST"] != nil))
func remoteFolderSize() throws {
    let host = ProcessInfo.processInfo.environment["TC_REMOTE_TEST_HOST"]!
    let base = ProcessInfo.processInfo.environment["TC_REMOTE_TEST_DIR"] ?? "/tmp"
    let s = try Sandbox()
    let remoteRoot = URL.remote(host: host, path: "\(base)/tc-size-\(UUID().uuidString)")
    let awkward = remoteRoot.child(#"sp ace 'q' "d" $HOME & ü文🎉"#)
    try SFTP.makeDirectory(awkward)
    try SFTP.makeDirectory(remoteRoot.child("empty"))
    defer { try? SFTP.remove(remoteRoot, isDirectory: true) }
    let big = try s.file("big.bin", String(repeating: "x", count: 300_000))
    try SFTP.upload(file: big, to: awkward.child("big.bin"))

    let size = try FolderSize.measure(awkward)
    #expect(size >= 300_000 && size < 1_000_000)
    #expect(try FolderSize.measure(remoteRoot) >= size)
    #expect(try FolderSize.measure(remoteRoot.child("empty")) < 100_000) // a folder's own block counts on Linux
    #expect(throws: SFTPError.self) { try FolderSize.measure(remoteRoot.child("gone")) }

    let cancelled = TransferProgress()
    cancelled.cancel()
    #expect(throws: (any Error).self) { try FolderSize.measure(remoteRoot, progress: cancelled) }
}
