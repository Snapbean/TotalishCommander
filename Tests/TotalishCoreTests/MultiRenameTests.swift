import Foundation
import Testing
@testable import TotalishCore

private func item(_ name: String, directory: Bool = false, modified: Date? = nil, in folder: URL = URL(fileURLWithPath: "/data")) -> FileItem {
    FileItem(url: folder.child(name), name: name, isDirectory: directory, isHidden: name.hasPrefix("."), size: 0, modified: modified)
}

private func rule(_ change: (inout RenameRule) -> Void) -> RenameRule {
    var rule = RenameRule()
    change(&rule)
    return rule
}

/// Runs the steps on a set of names, failing if a step meets an existing name or a missing source.
private func simulate(_ renames: [Rename], existing: [String]) throws -> Set<String> {
    var names = Set(existing)
    for step in MultiRename.steps(for: renames, existing: existing) {
        try #require(names.contains(step.from), "\(step.from) is missing")
        try #require(!names.contains(step.to), "\(step.to) would be overwritten")
        names.remove(step.from)
        names.insert(step.to)
    }
    return names
}

@Test func defaultRuleKeepsEveryName() throws {
    let items = [item("a.txt"), item("sp ace 'q' & co.txt"), item("Makefile"), item(".zshrc"), item("archive.tar.gz"),
                 item("My Folder.d", directory: true), item("ünï cödé.JPG")]
    #expect(try MultiRename.names(for: items, rule: RenameRule()) == items.map(\.name))
    #expect(try MultiRename.names(for: [], rule: RenameRule()) == [])
}

@Test func expandsPatternPlaceholders() throws {
    let date = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 12)))
    let items = [item("IMG 1.jpg", modified: date), item("notes", modified: date), item("Trip", directory: true)]

    #expect(try MultiRename.names(for: items, rule: rule { $0.pattern = "[D] [N] ([C]).[E]" })
            == ["2026-03-09 IMG 1 (1).jpg", "2026-03-09 notes (2)", " Trip (3)"])
    // Counter: start, step and zero-padded digits.
    #expect(try MultiRename.names(for: items, rule: rule {
        $0.pattern = "holiday-[C].[E]"; $0.counterStart = 8; $0.counterStep = 2; $0.counterDigits = 3
    }) == ["holiday-008.jpg", "holiday-010", "holiday-012"])
    #expect(try MultiRename.names(for: items, rule: rule { $0.pattern = "[C]"; $0.counterStart = 1; $0.counterStep = -1; $0.counterDigits = 2 })
            == ["01", "00", "-01"])
    #expect(try MultiRename.names(for: [item("a")], rule: rule { $0.pattern = "[C]"; $0.counterDigits = 5_000_000 }) == ["000000001"])
    // Unknown brackets, an unclosed bracket and an empty pattern are literal.
    #expect(try MultiRename.names(for: [item("a.txt")], rule: rule { $0.pattern = "[X][n][N" }) == ["[X][n][N"])
    #expect(try MultiRename.names(for: [item("a.txt")], rule: rule { $0.pattern = "" }) == [""])
    // Only the pattern's own dot is dropped before an empty extension, never a dot of the name.
    #expect(try MultiRename.names(for: [item("file."), item("v1.2", directory: true)], rule: rule { $0.pattern = "[N][E]" }) == ["file.", "v1.2"])
    #expect(try MultiRename.names(for: [item("file."), item("notes")], rule: rule { $0.pattern = "[N].[E]" }) == ["file.", "notes"])
    #expect(try MultiRename.names(for: [item("notes")], rule: rule { $0.pattern = "[N]..[E]" }) == ["notes."])
    // A name that itself contains a placeholder is not expanded again.
    #expect(try MultiRename.names(for: [item("[C] [E].txt")], rule: rule { $0.pattern = "[N]-[C].[E]" }) == ["[C] [E]-1.txt"])
}

@Test func searchesAndReplaces() throws {
    let items = [item("a.b (1).txt"), item("IMG_0042.JPG")]
    // Plain text: regex characters are literal, every occurrence is replaced, also in the extension.
    #expect(try MultiRename.names(for: items, rule: rule { $0.search = "."; $0.replacement = "_" }) == ["a_b (1)_txt", "IMG_0042_JPG"])
    #expect(try MultiRename.names(for: items, rule: rule { $0.search = " (1)"; $0.replacement = "" }) == ["a.b.txt", "IMG_0042.JPG"])
    #expect(try MultiRename.names(for: items, rule: rule { $0.search = "$1"; $0.replacement = "x" }) == items.map(\.name))
    // An empty search changes nothing, whatever the replacement.
    #expect(try MultiRename.names(for: items, rule: rule { $0.replacement = "x"; $0.isRegex = true }) == items.map(\.name))
    // Regex with groups.
    #expect(try MultiRename.names(for: items, rule: rule { $0.search = #"^IMG_0*(\d+)"#; $0.replacement = "photo $1"; $0.isRegex = true })
            == ["a.b (1).txt", "photo 42.JPG"])
    // The pattern is applied first.
    #expect(try MultiRename.names(for: items, rule: rule { $0.pattern = "[C]-[N].[E]"; $0.search = "-"; $0.replacement = " " })
            == ["1 a.b (1).txt", "2 IMG_0042.JPG"])
    #expect(throws: (any Error).self) {
        try MultiRename.names(for: items, rule: rule { $0.search = "(["; $0.isRegex = true })
    }
    // The same text is fine when it is not a regex.
    #expect(try MultiRename.names(for: [item("a([.txt")], rule: rule { $0.search = "(["; $0.replacement = "" }) == ["a.txt"])
}

@Test func changesCase() throws {
    let items = [item("my HOLIDAY photo.JPG"), item("READ me", directory: true), item(".Zshrc"), item("ÉTÉ à paris.Txt")]
    #expect(try MultiRename.names(for: items, rule: rule { $0.letterCase = .lower })
            == ["my holiday photo.jpg", "read me", ".zshrc", "été à paris.txt"])
    #expect(try MultiRename.names(for: items, rule: rule { $0.letterCase = .upper })
            == ["MY HOLIDAY PHOTO.JPG", "READ ME", ".ZSHRC", "ÉTÉ À PARIS.TXT"])
    // Title case leaves the extension alone.
    #expect(try MultiRename.names(for: items, rule: rule { $0.letterCase = .title })
            == ["My Holiday Photo.JPG", "Read Me", ".Zshrc", "Été À Paris.Txt"])
    // Case comes last: after pattern and replacement.
    #expect(try MultiRename.names(for: [item("a.txt")], rule: rule { $0.search = "a"; $0.replacement = "Big Name"; $0.letterCase = .upper })
            == ["BIG NAME.TXT"])
}

@Test func findsConflicts() {
    let existing = ["a.txt", "b.txt", "c.txt", "Other.txt", ".hidden"]
    func problems(_ pairs: [(String, String)]) -> [MultiRename.Problem?] {
        MultiRename.problems(in: pairs.map { Rename(from: $0.0, to: $0.1) }, existing: existing)
    }
    #expect(problems([]) == [])
    #expect(problems([("a.txt", "a.txt"), ("b.txt", "new.txt")]) == [nil, nil])
    // Two files getting the same name.
    #expect(problems([("a.txt", "x.txt"), ("b.txt", "x.txt"), ("c.txt", "y.txt")]) == [.duplicate, .duplicate, nil])
    // A name taken by a file that is not renamed, or by one that keeps its name. Case does not make it free.
    #expect(problems([("a.txt", "other.TXT")]) == [.exists])
    #expect(problems([("a.txt", ".hidden")]) == [.exists])
    #expect(problems([("a.txt", "b.txt"), ("b.txt", "b.txt")]) == [.exists, nil])
    // Swaps and chains free the names they need.
    #expect(problems([("a.txt", "b.txt"), ("b.txt", "a.txt")]) == [nil, nil])
    #expect(problems([("a.txt", "b.txt"), ("b.txt", "c.txt"), ("c.txt", "d.txt")]) == [nil, nil, nil])
    // Changing only the case of a name is fine.
    #expect(problems([("a.txt", "A.TXT")]) == [nil])
    // Names that cannot exist.
    #expect(problems([("a.txt", ""), ("b.txt", "x/y"), ("c.txt", ".."), ("Other.txt", ".")]) == [.invalid, .invalid, .invalid, .invalid])
    // Control characters: a newline would start a new sftp command.
    #expect(problems([("a.txt", "x\nrm y"), ("b.txt", "x\ry"), ("c.txt", "x\0y"), ("Other.txt", "tab\there")])
            == [.invalid, .invalid, .invalid, .invalid])
    // Spaces and special characters are ordinary names.
    #expect(problems([("a.txt", "sp ace 'q' & \"co\".txt"), ("b.txt", " ")]) == [nil, nil])
    // On a case-sensitive folder holding both "x" and "X", renaming one away does not free the other.
    #expect(MultiRename.problems(in: [Rename(from: "x", to: "y"), Rename(from: "a", to: "X")], existing: ["x", "X", "a"]) == [nil, .exists])
    // Composed and decomposed forms of the same name collide.
    #expect(MultiRename.problems(in: [Rename(from: "a", to: "u\u{308}")], existing: ["a", "ü"]) == [.exists])
}

@Test func ordersSwapsAndChains() throws {
    func rename(_ pairs: [(String, String)], existing: [String]) throws -> Set<String> {
        try simulate(pairs.map { Rename(from: $0.0, to: $0.1) }, existing: existing)
    }
    #expect(MultiRename.steps(for: [], existing: ["a"]).isEmpty)
    #expect(MultiRename.steps(for: [Rename(from: "a", to: "a")], existing: ["a"]).isEmpty)
    #expect(MultiRename.steps(for: [Rename(from: "a", to: "b")], existing: ["a"]) == [Rename(from: "a", to: "b")])
    #expect(MultiRename.steps(for: [Rename(from: "a", to: "A")], existing: ["a"]) == [Rename(from: "a", to: "A")])

    #expect(try rename([("a", "b"), ("b", "a")], existing: ["a", "b", "z"]) == ["a", "b", "z"])
    // Chains in both directions, whatever the order they are given in.
    #expect(try rename([("a", "b"), ("b", "c"), ("c", "d")], existing: ["a", "b", "c"]) == ["b", "c", "d"])
    #expect(try rename([("c", "d"), ("b", "c"), ("a", "b")], existing: ["a", "b", "c"]) == ["b", "c", "d"])
    // A cycle of three plus an unrelated rename.
    #expect(try rename([("a", "b"), ("b", "c"), ("c", "a"), ("x y", "x-y")], existing: ["a", "b", "c", "x y"]) == ["a", "b", "c", "x-y"])
    // Temporary names avoid names that exist or are about to.
    #expect(try rename([("a", "b"), ("b", "a"), ("c", "tc-rename-2.tmp")], existing: ["a", "b", "c", "TC-Rename-1.tmp"])
            == ["a", "b", "TC-Rename-1.tmp", "tc-rename-2.tmp"])
    // A case-sensitive folder with "x" and "X": taking the other one's name is not a case-only change of
    // one's own name, so it must not go there directly while the other file still has it.
    #expect(MultiRename.problems(in: [Rename(from: "X", to: "x"), Rename(from: "x", to: "b")], existing: ["x", "X"]) == [nil, nil])
    #expect(try rename([("X", "x"), ("x", "b")], existing: ["x", "X"]) == ["x", "b"])
    #expect(try rename([("x", "b"), ("X", "x")], existing: ["x", "X"]) == ["x", "b"])
    #expect(try rename([("x", "X"), ("X", "y")], existing: ["x", "X"]) == ["X", "y"])
    #expect(try rename([("X", "y"), ("x", "X")], existing: ["x", "X"]) == ["X", "y"])
}

@Test func takesBackDoneStepsWhenOneFails() {
    struct Failure: LocalizedError { var errorDescription: String? { "connection lost" } }
    // An in-memory folder; `failing` are the 1-based numbers of the rename calls that fail.
    func run(_ steps: [Rename], names: Set<String>, failing: Set<Int>) -> (names: Set<String>, error: String?) {
        var names = names, call = 0
        do {
            try MultiRename.run(steps) { step in
                call += 1
                if failing.contains(call) || !names.contains(step.from) || names.contains(step.to) { throw Failure() }
                names.remove(step.from)
                names.insert(step.to)
            }
            return (names, nil)
        } catch {
            return (names, error.localizedDescription)
        }
    }
    let swap = MultiRename.steps(for: [Rename(from: "a", to: "b"), Rename(from: "b", to: "a"), Rename(from: "c", to: "d")],
                                 existing: ["a", "b", "c"])
    #expect(swap.count == 5)
    #expect(run(swap, names: ["a", "b", "c"], failing: []) == (["a", "b", "d"], nil))
    // Whichever step fails, everything is back under its old name and the error is the original one.
    for step in 1...5 {
        #expect(run(swap, names: ["a", "b", "c"], failing: [step]) == (["a", "b", "c"], "connection lost"))
    }
    // The connection drops in the middle of the swap and stays down: nothing can be put back,
    // and the message says where the files are now.
    let stranded = run(swap, names: ["a", "b", "c"], failing: Set(4...9))
    #expect(stranded.names == ["tc-rename-1.tmp", "tc-rename-2.tmp", "d"])
    #expect(stranded.error == """
        connection lost

        Not everything could be put back:
        "a" is now named "tc-rename-1.tmp".
        "b" is now named "tc-rename-2.tmp".
        "c" is now named "d".
        """)
    // Only part of the way back fails ("a" is stuck under the name "b", which blocks "b" too):
    // the files still out of place are reported, the one that was put back is not.
    let partly = run(swap, names: ["a", "b", "c"], failing: [5, 6])
    #expect(partly.names == ["b", "tc-rename-2.tmp", "c"])
    #expect(partly.error == """
        connection lost

        Not everything could be put back:
        "a" is now named "b".
        "b" is now named "tc-rename-2.tmp".
        """)
}

@Test func aStepNeverReplacesAFile() throws {
    let s = try Sandbox()
    try s.file("a.txt", "A"); try s.file("b.txt", "B"); try s.file("c.txt", "C")
    _ = try s.dir("dir"); _ = try s.dir("other")
    #expect(throws: (any Error).self) { try MultiRename.rename(Rename(from: "a.txt", to: "b.txt"), in: s.root) }
    #expect(throws: (any Error).self) { try MultiRename.rename(Rename(from: "dir", to: "other"), in: s.root) }
    #expect(throws: (any Error).self) { try MultiRename.rename(Rename(from: "a.txt", to: "other"), in: s.root) }
    #expect(s.read("a.txt") == "A" && s.read("b.txt") == "B" && s.exists("dir") && s.exists("other"))

    // A file appears under a new name after the folder was checked: the batch stops there and the
    // rename already done is taken back.
    let steps = [Rename(from: "a.txt", to: "a2.txt"), Rename(from: "c.txt", to: "b.txt")]
    #expect(throws: (any Error).self) { try MultiRename.run(steps) { try MultiRename.rename($0, in: s.root) } }
    #expect(s.read("a.txt") == "A" && s.read("b.txt") == "B" && s.read("c.txt") == "C" && !s.exists("a2.txt"))
}

@Test func renamesLocalFilesAndUndoes() throws {
    let s = try Sandbox()
    try s.file("one.txt", "1"); try s.file("two.txt", "2"); try s.file("sp ace 'q' & co.txt", "Q"); try s.file("keep.txt", "K")
    try s.file(".hidden", "H"); try s.file("folder/inner.txt", "I")

    // Swap, a name with special characters, a folder and a case-only change in one batch.
    let renames = [Rename(from: "one.txt", to: "two.txt"), Rename(from: "two.txt", to: "one.txt"),
                   Rename(from: "sp ace 'q' & co.txt", to: "\"quoted\" [1] $x.txt"), Rename(from: "folder", to: "Folder"),
                   Rename(from: "keep.txt", to: "keep.txt")]
    try MultiRename.perform(renames, in: s.root)
    #expect(s.read("one.txt") == "2" && s.read("two.txt") == "1")
    #expect(s.read("\"quoted\" [1] $x.txt") == "Q" && !s.exists("sp ace 'q' & co.txt"))
    #expect(try FileManager.default.contentsOfDirectory(atPath: s.root.path).sorted()
            == ["\"quoted\" [1] $x.txt", ".hidden", "Folder", "keep.txt", "one.txt", "two.txt"])
    #expect(s.read("Folder/inner.txt") == "I")

    // Undo: the same renames backwards.
    try MultiRename.perform(renames.map { Rename(from: $0.to, to: $0.from) }, in: s.root)
    #expect(s.read("one.txt") == "1" && s.read("two.txt") == "2" && s.read("sp ace 'q' & co.txt") == "Q")
    #expect(try FileManager.default.contentsOfDirectory(atPath: s.root.path).sorted()
            == [".hidden", "folder", "keep.txt", "one.txt", "sp ace 'q' & co.txt", "two.txt"])
}

@Test func refusesToOverwriteAndChangesNothing() throws {
    let s = try Sandbox()
    try s.file("a.txt", "A"); try s.file("b.txt", "B"); try s.file(".hidden", "H")
    func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: s.root.path).sorted() }

    // A hidden file the panel did not show still counts; the valid rename of the batch is not done either.
    #expect(throws: (any Error).self) {
        try MultiRename.perform([Rename(from: "b.txt", to: "c.txt"), Rename(from: "a.txt", to: ".hidden")], in: s.root)
    }
    #expect(throws: (any Error).self) { try MultiRename.perform([Rename(from: "a.txt", to: "b.txt")], in: s.root) }
    #expect(throws: (any Error).self) {
        try MultiRename.perform([Rename(from: "a.txt", to: "x"), Rename(from: "b.txt", to: "x")], in: s.root)
    }
    // A file that disappeared since the preview.
    #expect(throws: (any Error).self) { try MultiRename.perform([Rename(from: "gone.txt", to: "x")], in: s.root) }
    #expect(try names() == [".hidden", "a.txt", "b.txt"])
    #expect(s.read("a.txt") == "A" && s.read("b.txt") == "B" && s.read(".hidden") == "H")

    try MultiRename.perform([], in: s.root)
    #expect(try names() == [".hidden", "a.txt", "b.txt"])
}

/// Multi-rename on a real machine. Opt-in like `remoteRoundTrip` (same environment variables).
@Test(.enabled(if: ProcessInfo.processInfo.environment["TC_REMOTE_TEST_HOST"] != nil))
func remoteMultiRename() throws {
    let host = ProcessInfo.processInfo.environment["TC_REMOTE_TEST_HOST"]!
    let base = ProcessInfo.processInfo.environment["TC_REMOTE_TEST_DIR"] ?? "/tmp"
    let s = try Sandbox()
    try s.file("up/one.txt", "1"); try s.file("up/two.txt", "2"); try s.file("up/sp ace 'q' & co.txt", "Q")
    try s.file("up/.hidden", "H"); try s.file("up/IMG_0007.JPG", "I")
    let remoteRoot = URL.remote(host: host, path: "\(base)/tc-rename-\(UUID().uuidString)")
    try SFTP.makeDirectory(remoteRoot)
    defer { try? SFTP.remove(remoteRoot, isDirectory: true) }
    #expect(Transfers.transfer(.copy, plan: try Transfers.plan(sources: [s.root.appendingPathComponent("up")], destination: remoteRoot),
                               policy: .skip).isEmpty)
    let folder = remoteRoot.child("up")
    func names() throws -> [String] { try SFTP.list(folder, showHidden: true).filter { !$0.isParentLink }.map(\.name).sorted() }
    func content(_ name: String) throws -> String? {
        let local = s.root.appendingPathComponent("check-\(UUID().uuidString)")
        try SFTP.download(folder.child(name), to: local)
        return try String(contentsOf: local, encoding: .utf8)
    }

    // From a listing through the rule to the renames, as the dialog does it.
    let items = try SFTP.list(folder, showHidden: false).filter { !$0.isParentLink }
    #expect(items.map(\.name) == ["IMG_0007.JPG", "one.txt", "sp ace 'q' & co.txt", "two.txt"])
    let planned = try MultiRename.names(for: items, rule: rule { $0.pattern = "[C] [N].[E]"; $0.counterDigits = 2; $0.letterCase = .lower })
    #expect(planned == ["01 img_0007.jpg", "02 one.txt", "03 sp ace 'q' & co.txt", "04 two.txt"])
    let renames = zip(items, planned).map { Rename(from: $0.name, to: $1) }
    try MultiRename.perform(renames, in: folder)
    #expect(try names() == [".hidden"] + planned)
    #expect(try content("03 sp ace 'q' & co.txt") == "Q")

    // Undo, then a swap.
    try MultiRename.perform(renames.map { Rename(from: $0.to, to: $0.from) }, in: folder)
    #expect(try names() == [".hidden", "IMG_0007.JPG", "one.txt", "sp ace 'q' & co.txt", "two.txt"])
    try MultiRename.perform([Rename(from: "one.txt", to: "two.txt"), Rename(from: "two.txt", to: "one.txt")], in: folder)
    #expect(try content("one.txt") == "2")
    #expect(try content("two.txt") == "1")
    #expect(try names() == [".hidden", "IMG_0007.JPG", "one.txt", "sp ace 'q' & co.txt", "two.txt"])

    // Existing files, also hidden ones, are never overwritten: the whole batch is refused.
    #expect(throws: (any Error).self) {
        try MultiRename.perform([Rename(from: "IMG_0007.JPG", to: "x.jpg"), Rename(from: "one.txt", to: ".hidden")], in: folder)
    }
    #expect(throws: (any Error).self) { try MultiRename.perform([Rename(from: "one.txt", to: "two.txt")], in: folder) }
    #expect(try names() == [".hidden", "IMG_0007.JPG", "one.txt", "sp ace 'q' & co.txt", "two.txt"])
    #expect(try content(".hidden") == "H")
    #expect(try content("two.txt") == "1")

    // A single step refuses a target that appeared after the check (the server's default rename would replace it).
    #expect(throws: (any Error).self) { try MultiRename.rename(Rename(from: "one.txt", to: "two.txt"), in: folder) }
    #expect(throws: (any Error).self) { try MultiRename.rename(Rename(from: "one.txt", to: ".hidden"), in: folder) }
    #expect(try content("one.txt") == "2")
    #expect(try content("two.txt") == "1")
    #expect(try content(".hidden") == "H")
    // … and so a batch that meets one stops and takes back what it did.
    let steps = [Rename(from: "IMG_0007.JPG", to: "moved.jpg"), Rename(from: "one.txt", to: "two.txt")]
    #expect(throws: (any Error).self) { try MultiRename.run(steps) { try MultiRename.rename($0, in: folder) } }
    #expect(try names() == [".hidden", "IMG_0007.JPG", "one.txt", "sp ace 'q' & co.txt", "two.txt"])
    // Changing only the case works, whether or not the server tells cases apart.
    try MultiRename.perform([Rename(from: "one.txt", to: "ONE.txt")], in: folder)
    #expect(try names().contains("ONE.txt") && !(try names().contains("one.txt")))
}
