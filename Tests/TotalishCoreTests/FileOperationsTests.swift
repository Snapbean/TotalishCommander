import Foundation
import Testing
@testable import TotalishCore

/// A scratch folder under the temporary directory, removed with everything in it when the sandbox goes away.
final class Sandbox: Sendable {
    let root: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("tc-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: root) }
    func dir(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    @discardableResult
    func file(_ path: String, _ content: String = "x") throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
    func read(_ path: String) -> String? {
        try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }
    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }
}

@Test func listingPutsParentThenDirsThenFiles() throws {
    let s = try Sandbox()
    try s.file("b.txt"); try s.file("A.txt"); _ = try s.dir("zdir"); try s.file(".hidden")
    let names = try DirectoryLister.list(s.root, showHidden: false).map(\.name)
    #expect(names == ["..", "zdir", "A.txt", "b.txt"])
    let withHidden = try DirectoryLister.list(s.root, showHidden: true).map(\.name)
    #expect(withHidden.contains(".hidden"))
}

/// Like the OneDrive link macOS puts in the home folder: a link to a folder is listed with the folders,
/// a link to a file (or to nothing) with the files.
@Test func aSymlinkToAFolderIsListedAsAFolder() throws {
    let s = try Sandbox()
    let fm = FileManager.default
    try fm.createSymbolicLink(at: s.root.appendingPathComponent("to folder"), withDestinationURL: try s.dir("real"))
    try fm.createSymbolicLink(at: s.root.appendingPathComponent("to file"), withDestinationURL: try s.file("f.txt"))
    try fm.createSymbolicLink(atPath: s.root.appendingPathComponent("dangling").path, withDestinationPath: "gone")
    let items = try DirectoryLister.list(s.root, showHidden: false)
    #expect(items.map(\.name) == ["..", "real", "to folder", "dangling", "f.txt", "to file"])
    #expect(items.filter(\.isDirectory).map(\.name) == ["..", "real", "to folder"])

    // Through the link, the entries come under their real paths, as walks name them, and a folder among
    // them copies with what it holds.
    try s.file("real/sub/inside.txt", "I")
    let sub = try #require(try DirectoryLister.list(s.root.appendingPathComponent("to folder"), showHidden: false)
        .first { $0.name == "sub" })
    #expect(sub.url.resolvingSymlinksInPath().path == s.root.appendingPathComponent("real/sub").resolvingSymlinksInPath().path)
    #expect(Transfers.transfer(.copy, plan: [(sub.url, s.root.appendingPathComponent("copy"))], policy: .skip).isEmpty)
    #expect(s.read("copy/inside.txt") == "I")
}

/// One panel on a symlinked folder, the other on the real one: copying a file across is copying it onto
/// itself, which keeps both, not a conflict whose overwrite would delete it. A move is refused.
@Test func aFileReachedThroughALinkedFolderIsKnownAsItself() throws {
    let s = try Sandbox()
    let real = try s.dir("real")
    try s.file("real/a.txt", "A")
    let link = s.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    let plan: Transfers.Plan = [(link.appendingPathComponent("a.txt"), real.appendingPathComponent("a.txt"))]

    #expect(try Transfers.conflicts(in: plan).isEmpty)
    #expect(Transfers.transfer(.copy, plan: plan, policy: .overwrite).isEmpty)
    #expect(s.read("real/a.txt") == "A" && s.read("real/a (2).txt") == "A")
    let errors = Transfers.transfer(.move, plan: plan, policy: .overwrite)
    #expect(errors.map(\.message).contains { $0.contains("the same") })
    #expect(s.read("real/a.txt") == "A")
}

/// A link to a folder is copied as the link: what the folder holds can't be in conflict.
@Test func aLinkToAFolderIsOneConflictNotTheFilesItLeadsTo() throws {
    let s = try Sandbox()
    try s.file("elsewhere/x.txt")
    try FileManager.default.createSymbolicLink(at: try s.dir("source/A").appendingPathComponent("lnk"),
                                               withDestinationURL: s.root.appendingPathComponent("elsewhere"))
    try s.file("target/A/lnk/x.txt")
    let conflicts = try Transfers.conflicts(in: [(s.root.appendingPathComponent("source/A"), s.root.appendingPathComponent("target/A"))])
    #expect(conflicts.map(\.target.lastPathComponent) == ["lnk"])
}

@Test func splitsExtension() {
    let f = FileItem(url: URL(fileURLWithPath: "/x/archive.tar.gz"), name: "archive.tar.gz", isDirectory: false, isHidden: false, size: 0, modified: nil)
    #expect(f.baseName == "archive.tar" && f.fileExtension == "gz")
    let dot = FileItem(url: URL(fileURLWithPath: "/x/.zshrc"), name: ".zshrc", isDirectory: false, isHidden: true, size: 0, modified: nil)
    #expect(dot.baseName == ".zshrc" && dot.fileExtension == "")
}

@Test func splitsExtensionLikeNSString() {
    let names = ["Report v2.1 final", "a.b c", "a. b", "a.", "..foo", "a..", "x.tar.gz", "photo.JPG", "a.\u{00A0}b",
                 "a.b\u{200E}", "a.b\tc", "a.é", "übung 1.pdf", "x.y\u{202E}z", "...", "a.b.c d"]
    for name in names {
        let item = FileItem(url: URL(fileURLWithPath: "/x/" + name), name: name, isDirectory: false, isHidden: false,
                            size: 0, modified: nil)
        let ext = (name as NSString).pathExtension
        #expect(item.fileExtension == ext, "\(name.debugDescription)")
        #expect(item.baseName == (ext.isEmpty ? name : String(name.dropLast(ext.count + 1))), "\(name.debugDescription)")
    }
}

@Test func copiesIntoDirectory() throws {
    let s = try Sandbox()
    let a = try s.file("left/a.txt", "A")
    let d = try s.dir("left/sub"); try s.file("left/sub/inner.txt", "I")
    let right = try s.dir("right")
    let plan = try Transfers.plan(sources: [a, d], destination: right)
    let errors = Transfers.transfer(.copy, plan: plan, policy: .skip)
    #expect(errors.isEmpty)
    #expect(s.read("right/a.txt") == "A")
    #expect(s.read("right/sub/inner.txt") == "I")
    #expect(s.exists("left/a.txt"))
}

@Test func moveRemovesSource() throws {
    let s = try Sandbox()
    let a = try s.file("left/a.txt", "A")
    let right = try s.dir("right")
    Transfers.transfer(.move, plan: try Transfers.plan(sources: [a], destination: right), policy: .skip)
    #expect(s.read("right/a.txt") == "A")
    #expect(!s.exists("left/a.txt"))
}

@Test func singleSourceToNewNameRenames() throws {
    let s = try Sandbox()
    let a = try s.file("a.txt", "A")
    Transfers.transfer(.move, plan: try Transfers.plan(sources: [a], destination: s.root.appendingPathComponent("b.txt")), policy: .skip)
    #expect(s.read("b.txt") == "A" && !s.exists("a.txt"))
}

@Test func conflictsAndPolicies() throws {
    let s = try Sandbox()
    let a = try s.file("left/a.txt", "new")
    let d = try s.dir("left/sub"); try s.file("left/sub/x.txt", "newx"); try s.file("left/sub/y.txt", "y")
    try s.file("right/a.txt", "old"); try s.file("right/sub/x.txt", "oldx")
    let plan = try Transfers.plan(sources: [a, d], destination: s.root.appendingPathComponent("right"))
    let conflicts = try Transfers.conflicts(in: plan).map(\.target.lastPathComponent).sorted()
    #expect(conflicts == ["a.txt", "x.txt"])

    Transfers.transfer(.copy, plan: plan, policy: .skip)
    #expect(s.read("right/a.txt") == "old" && s.read("right/sub/x.txt") == "oldx" && s.read("right/sub/y.txt") == "y")

    Transfers.transfer(.copy, plan: plan, policy: .overwrite)
    #expect(s.read("right/a.txt") == "new" && s.read("right/sub/x.txt") == "newx")
}

@Test func aCopyOntoItselfKeepsBothAndAMoveOntoItselfOrACopyIntoItselfIsRefused() throws {
    let s = try Sandbox()
    let a = try s.file("a.txt", "a")
    let d = try s.dir("d"); try s.file("d/x.txt", "x")
    // As when pasting into the folder the files came from: no conflict to ask about, the copies get free names.
    let plan = try Transfers.plan(sources: [a, d], destination: s.root)
    #expect(try Transfers.conflicts(in: plan).isEmpty)
    #expect(Transfers.transfer(.copy, plan: plan, policy: .skip).isEmpty)
    #expect(s.read("a.txt") == "a" && s.read("a (2).txt") == "a")
    #expect(s.read("d/x.txt") == "x" && s.read("d (2)/x.txt") == "x")

    #expect(Transfers.transfer(.move, plan: try Transfers.plan(sources: [a], destination: s.root), policy: .overwrite).count == 1)
    #expect(Transfers.transfer(.copy, plan: try Transfers.plan(sources: [d], destination: d), policy: .overwrite).count == 1)
    #expect(s.exists("a.txt") && !s.exists("a (3).txt"))
}

@Test func moveMergesDirectoriesAndRemovesEmptySource() throws {
    let s = try Sandbox()
    let d = try s.dir("left/sub"); try s.file("left/sub/y.txt", "y")
    try s.file("right/sub/x.txt", "x")
    Transfers.transfer(.move, plan: try Transfers.plan(sources: [d], destination: s.root.appendingPathComponent("right")), policy: .skip)
    #expect(s.exists("right/sub/x.txt") && s.exists("right/sub/y.txt"))
    #expect(!s.exists("left/sub"))
}

private func item(_ name: String, dir: Bool = false, size: Int64 = 0, age: TimeInterval = 0) -> FileItem {
    FileItem(url: URL(fileURLWithPath: "/x/\(name)"), name: name, isDirectory: dir, isHidden: false,
             size: size, modified: Date(timeIntervalSince1970: 1_000_000 - age))
}

@Test func sortsBySizeDateAndExtKeepingFoldersFirst() {
    let parent = FileItem(url: URL(fileURLWithPath: "/"), name: "..", isDirectory: true, isHidden: false,
                          size: 0, modified: nil, isParentLink: true)
    let items = [item("b.txt", size: 10, age: 5), item("a.pdf", size: 300, age: 1), item("c.md", size: 20, age: 9),
                 item("zdir", dir: true, age: 0), item("adir", dir: true, age: 50), parent]

    #expect(FileSortOrder(key: .name).sorted(items).map(\.name) == ["..", "adir", "zdir", "a.pdf", "b.txt", "c.md"])
    #expect(FileSortOrder(key: .name, ascending: false).sorted(items).map(\.name) == ["..", "zdir", "adir", "c.md", "b.txt", "a.pdf"])
    #expect(FileSortOrder(key: .size, ascending: false).sorted(items).map(\.name) == ["..", "zdir", "adir", "a.pdf", "c.md", "b.txt"])
    #expect(FileSortOrder(key: .date).sorted(items).map(\.name) == ["..", "adir", "zdir", "c.md", "b.txt", "a.pdf"])
    #expect(FileSortOrder(key: .ext).sorted(items).map(\.name) == ["..", "adir", "zdir", "c.md", "a.pdf", "b.txt"])
}

@Test func sortOrderRoundTripsThroughStorage() {
    for key in SortKey.allCases {
        for ascending in [true, false] {
            let order = FileSortOrder(key: key, ascending: ascending)
            #expect(FileSortOrder(storageValue: order.storageValue) == order)
        }
    }
    #expect(FileSortOrder(storageValue: "bogus") == nil)
    #expect(FileSortOrder(storageValue: "size:sideways") == nil)
}

@Test func reportsProgressForLocalCopies() throws {
    let s = try Sandbox()
    try s.file("src/a.bin", String(repeating: "a", count: 1000))
    try s.file("src/sub/b.bin", String(repeating: "b", count: 500))
    _ = try s.dir("src/empty")
    let dst = try s.dir("dst")
    let progress = TransferProgress()
    let errors = Transfers.transfer(.copy, plan: try Transfers.plan(sources: [s.root.appendingPathComponent("src")], destination: dst),
                                    policy: .skip, progress: progress)
    #expect(errors.isEmpty)
    #expect(progress.snapshot.totalBytes == 1500 && progress.snapshot.doneBytes == 1500)
    #expect(s.read("dst/src/sub/b.bin")?.count == 500)
    #expect(s.exists("dst/src/empty"))

    // Copying again with "skip" moves nothing but still completes the bar.
    let again = TransferProgress()
    Transfers.transfer(.copy, plan: try Transfers.plan(sources: [s.root.appendingPathComponent("src")], destination: dst),
                       policy: .skip, progress: again)
    #expect(again.snapshot.totalBytes == 1500 && again.snapshot.doneBytes == 1500)
}

@Test func localMoveOnSameVolumeIsARename() throws {
    let s = try Sandbox()
    try s.file("src/big.bin", String(repeating: "x", count: 4000))
    let progress = TransferProgress()
    Transfers.transfer(.move, plan: try Transfers.plan(sources: [s.root.appendingPathComponent("src")], destination: try s.dir("dst")),
                       policy: .skip, progress: progress)
    #expect(s.exists("dst/src/big.bin") && !s.exists("src"))
    #expect(progress.snapshot.doneBytes == 4000)
}

@Test func cancelledTransferCopiesNothingAndReportsNoError() throws {
    let s = try Sandbox()
    try s.file("src/a.txt", "A")
    let progress = TransferProgress()
    progress.cancel()
    let errors = Transfers.transfer(.move, plan: try Transfers.plan(sources: [s.root.appendingPathComponent("src")], destination: try s.dir("dst")),
                                    policy: .skip, progress: progress)
    #expect(errors.isEmpty)
    #expect(!s.exists("dst/src") && s.read("src/a.txt") == "A")
}

/// "/" and a combining mark after it are one Character: the folder below is still inside.
@Test func aFolderIsNotCopiedIntoASubfolderWhoseNameStartsWithACombiningMark() throws {
    let s = try Sandbox()
    try s.file("a/in.txt")
    let inside = try s.dir("a/\u{301}sub")
    let errors = Transfers.transfer(.copy, plan: [(s.root.appendingPathComponent("a"), inside.appendingPathComponent("a"))],
                                    policy: .skip)
    #expect(errors.count == 1 && errors.first?.message.contains("into itself") == true, "\(errors)")
    #expect(!s.exists("a/\u{301}sub/a"))
}
