import Foundation
import Testing
@testable import TotalishCore

struct Sandbox {
    let root: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("tc-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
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

@Test func splitsExtension() {
    let f = FileItem(url: URL(fileURLWithPath: "/x/archive.tar.gz"), name: "archive.tar.gz", isDirectory: false, isHidden: false, size: 0, modified: nil)
    #expect(f.baseName == "archive.tar" && f.fileExtension == "gz")
    let dot = FileItem(url: URL(fileURLWithPath: "/x/.zshrc"), name: ".zshrc", isDirectory: false, isHidden: true, size: 0, modified: nil)
    #expect(dot.baseName == ".zshrc" && dot.fileExtension == "")
}

@Test func copiesIntoDirectory() throws {
    let s = try Sandbox()
    let a = try s.file("left/a.txt", "A")
    let d = try s.dir("left/sub"); try s.file("left/sub/inner.txt", "I")
    let right = try s.dir("right")
    let plan = FileOperations.plan(sources: [a, d], destination: right)
    let errors = FileOperations.transfer(.copy, plan: plan, policy: .skip)
    #expect(errors.isEmpty)
    #expect(s.read("right/a.txt") == "A")
    #expect(s.read("right/sub/inner.txt") == "I")
    #expect(s.exists("left/a.txt"))
}

@Test func moveRemovesSource() throws {
    let s = try Sandbox()
    let a = try s.file("left/a.txt", "A")
    let right = try s.dir("right")
    FileOperations.transfer(.move, plan: FileOperations.plan(sources: [a], destination: right), policy: .skip)
    #expect(s.read("right/a.txt") == "A")
    #expect(!s.exists("left/a.txt"))
}

@Test func singleSourceToNewNameRenames() throws {
    let s = try Sandbox()
    let a = try s.file("a.txt", "A")
    FileOperations.transfer(.move, plan: FileOperations.plan(sources: [a], destination: s.root.appendingPathComponent("b.txt")), policy: .skip)
    #expect(s.read("b.txt") == "A" && !s.exists("a.txt"))
}

@Test func conflictsAndPolicies() throws {
    let s = try Sandbox()
    let a = try s.file("left/a.txt", "new")
    let d = try s.dir("left/sub"); try s.file("left/sub/x.txt", "newx"); try s.file("left/sub/y.txt", "y")
    try s.file("right/a.txt", "old"); try s.file("right/sub/x.txt", "oldx")
    let plan = FileOperations.plan(sources: [a, d], destination: s.root.appendingPathComponent("right"))
    let conflicts = FileOperations.conflicts(in: plan).map(\.lastPathComponent).sorted()
    #expect(conflicts == ["a.txt", "x.txt"])

    FileOperations.transfer(.copy, plan: plan, policy: .skip)
    #expect(s.read("right/a.txt") == "old" && s.read("right/sub/x.txt") == "oldx" && s.read("right/sub/y.txt") == "y")

    FileOperations.transfer(.copy, plan: plan, policy: .overwrite)
    #expect(s.read("right/a.txt") == "new" && s.read("right/sub/x.txt") == "newx")
}

@Test func refusesCopyOntoItselfOrIntoItself() throws {
    let s = try Sandbox()
    let a = try s.file("a.txt")
    let d = try s.dir("d")
    #expect(FileOperations.transfer(.copy, plan: FileOperations.plan(sources: [a], destination: s.root), policy: .overwrite).count == 1)
    #expect(FileOperations.transfer(.copy, plan: FileOperations.plan(sources: [d], destination: d), policy: .overwrite).count == 1)
    #expect(s.exists("a.txt"))
}

@Test func moveMergesDirectoriesAndRemovesEmptySource() throws {
    let s = try Sandbox()
    let d = try s.dir("left/sub"); try s.file("left/sub/y.txt", "y")
    try s.file("right/sub/x.txt", "x")
    FileOperations.transfer(.move, plan: FileOperations.plan(sources: [d], destination: s.root.appendingPathComponent("right")), policy: .skip)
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
