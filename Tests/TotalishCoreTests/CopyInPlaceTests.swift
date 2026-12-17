import Foundation
import Testing
@testable import TotalishCore

/// ⇧F5: what the dialog proposes, where the cursor goes, and what the typed target makes of a copy
/// within one folder. The copying itself is that of F5.
struct CopyInPlaceTests {
    private func item(_ name: String, isDirectory: Bool = false) -> FileItem {
        FileItem(url: URL(fileURLWithPath: "/tmp/f/\(name)"), name: name, isDirectory: isDirectory, isHidden: false,
                 size: 0, modified: nil)
    }

    // MARK: - The proposed name

    @Test func proposesTheNextFreeNameWithTheBaseNameSelected() {
        let proposal = CopyInPlace.proposal(for: item("report.txt"), siblings: ["report.txt", "other.txt"])
        #expect(proposal.name == "report (2).txt")
        #expect(proposal.baseLength == "report (2)".utf16.count)
        // Numbers that are taken are passed over, whatever their case.
        #expect(CopyInPlace.proposal(for: item("report.txt"), siblings: ["report.txt", "Report (2).TXT"]).name == "report (3).txt")
    }

    @Test func aNameWithoutExtensionAndAFolderAreSelectedWhole() {
        let plain = CopyInPlace.proposal(for: item("README"), siblings: ["README"])
        #expect(plain.name == "README (2)" && plain.baseLength == plain.name.utf16.count)
        let dotfile = CopyInPlace.proposal(for: item(".zshrc"), siblings: [])
        #expect(dotfile.name == ".zshrc (2)" && dotfile.baseLength == dotfile.name.utf16.count)
        // A folder has no extension, also with a dot in its name.
        let folder = CopyInPlace.proposal(for: item("My.Folder", isDirectory: true), siblings: ["My.Folder"])
        #expect(folder.name == "My.Folder (2)" && folder.baseLength == folder.name.utf16.count)
    }

    @Test func theSelectionCountsInUTF16LikeTheTextField() {
        let proposal = CopyInPlace.proposal(for: item("😀 née.txt"), siblings: [])
        #expect(proposal.name == "😀 née (2).txt")
        #expect(proposal.baseLength == ("😀 née (2)" as NSString).length)
    }

    // MARK: - Where the cursor goes

    @Test func theCursorGoesToTheCopyOrToTheFirstFolderOnTheWayToIt() {
        let folder = URL(fileURLWithPath: "/tmp/a folder", isDirectory: true)
        func entry(_ input: String) -> String? {
            CopyInPlace.entry(of: folder, holding: Location.parse(input, relativeTo: folder))
        }
        #expect(entry("a (2).txt") == "a (2).txt")
        #expect(entry("backup/") == "backup")
        #expect(entry("backup/2026/a.txt") == "backup")
        #expect(entry("./sub/../a (2).txt") == "a (2).txt")
        // Elsewhere there is nothing to put the cursor on: not above, not beside, not the folder itself,
        // and not a folder whose name merely starts the same.
        #expect(entry("../a.txt") == nil)
        #expect(entry("/tmp/other/a.txt") == nil)
        #expect(entry(".") == nil)
        #expect(entry("/tmp/a folder 2/a.txt") == nil)
        #expect(entry("workserver:/tmp/a folder/a.txt") == nil)
    }

    @Test func onARemoteMachineTheCursorGoesByTheRemotePath() {
        let folder = URL.remote(host: "workserver", path: "/home/mira/docs")
        func entry(_ input: String) -> String? {
            CopyInPlace.entry(of: folder, holding: Location.parse(input, relativeTo: folder))
        }
        #expect(entry("a (2).txt") == "a (2).txt")
        #expect(entry("backup/a.txt") == "backup")
        #expect(entry("/home/mira/docs/sp ace/x") == "sp ace")
        #expect(entry("/home/mira/a.txt") == nil)
        #expect(entry("otherserver:/home/mira/docs/a.txt") == nil)
        // The same path on this Mac is another place.
        #expect(CopyInPlace.entry(of: folder, holding: URL(fileURLWithPath: "/home/mira/docs/a.txt")) == nil)
        let root = URL.remote(host: "workserver", path: "/")
        #expect(CopyInPlace.entry(of: root, holding: Location.parse("etc/hosts", relativeTo: root)) == "etc")
    }

    // MARK: - What the typed target makes of the copy

    @Test func aNewNameCopiesTheFileNextToItself() throws {
        let s = try Sandbox()
        let source = try s.file("f/a.txt", "A")
        let folder = s.root.appendingPathComponent("f")
        let plan = try Transfers.plan(sources: [source], destination: Location.parse("a (2).txt", relativeTo: folder))
        #expect(try Transfers.conflicts(in: plan).isEmpty)
        let errors = Transfers.transfer(.copy, plan: plan, policy: .skip, choices: [:])
        #expect(errors.isEmpty, "\(errors)")
        #expect(s.read("f/a.txt") == "A" && s.read("f/a (2).txt") == "A")
    }

    @Test func aNameThatIsTakenIsAskedAboutLikeInF5() throws {
        let s = try Sandbox()
        let source = try s.file("f/a.txt", "A")
        try s.file("f/b.txt", "B")
        let folder = s.root.appendingPathComponent("f")
        let plan = try Transfers.plan(sources: [source], destination: Location.parse("b.txt", relativeTo: folder))
        let conflicts = try Transfers.conflicts(in: plan)
        #expect(conflicts.map(\.target.lastPathComponent) == ["b.txt"])

        // Skip leaves the file that is there, Rename keeps both, Overwrite replaces it.
        for (policy, expected) in [(ConflictPolicy.skip, ["a.txt": "A", "b.txt": "B"]),
                                   (.rename, ["a.txt": "A", "b.txt": "B", "b (2).txt": "A"]),
                                   (.overwrite, ["a.txt": "A", "b.txt": "A", "b (2).txt": "A"])] {
            let choices = try #require(Transfers.resolve(conflicts) { _, _ in (policy, false) })
            let errors = Transfers.transfer(.copy, plan: plan, policy: .skip, choices: choices)
            #expect(errors.isEmpty, "\(errors)")
            for (name, content) in expected { #expect(s.read("f/\(name)") == content, "\(policy): \(name)") }
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == expected.count, "\(policy)")
        }
    }

    @Test func theNameOfTheFileItselfKeepsBothWithoutAsking() throws {
        let s = try Sandbox()
        let source = try s.file("f/a.txt", "A")
        let plan = try Transfers.plan(sources: [source], destination: Location.parse("a.txt", relativeTo: s.root.appendingPathComponent("f")))
        #expect(try Transfers.conflicts(in: plan).isEmpty)
        let errors = Transfers.transfer(.copy, plan: plan, policy: .skip, choices: [:])
        #expect(errors.isEmpty, "\(errors)")
        #expect(s.read("f/a.txt") == "A" && s.read("f/a (2).txt") == "A")
    }

    @Test func aFolderIsCopiedNextToItselfWithWhatItHolds() throws {
        let s = try Sandbox()
        try s.file("f/docs/sub/a.txt", "A")
        let folder = s.root.appendingPathComponent("f")
        let plan = try Transfers.plan(sources: [folder.appendingPathComponent("docs")],
                                      destination: Location.parse("docs (2)", relativeTo: folder))
        let errors = Transfers.transfer(.copy, plan: plan, policy: .skip, choices: [:])
        #expect(errors.isEmpty, "\(errors)")
        #expect(s.read("f/docs (2)/sub/a.txt") == "A" && s.read("f/docs/sub/a.txt") == "A")
    }

    @Test func severalFilesGoIntoAFolderThatIsMadeForThem() throws {
        let s = try Sandbox()
        let sources = [try s.file("f/a.txt", "A"), try s.file("f/b.txt", "B")]
        let folder = s.root.appendingPathComponent("f")
        let plan = try Transfers.plan(sources: sources, destination: Location.parse("backup/2026/", relativeTo: folder))
        #expect(try Transfers.conflicts(in: plan).isEmpty)
        let errors = Transfers.transfer(.copy, plan: plan, policy: .skip, choices: [:])
        #expect(errors.isEmpty, "\(errors)")
        #expect(s.read("f/backup/2026/a.txt") == "A" && s.read("f/backup/2026/b.txt") == "B")
        #expect(s.read("f/a.txt") == "A" && s.read("f/b.txt") == "B")

        // Into the folder again: now the files there are asked about.
        let again = try Transfers.conflicts(in: try Transfers.plan(sources: sources, destination: folder.appendingPathComponent("backup/2026")))
        #expect(again.map(\.target.lastPathComponent).sorted() == ["a.txt", "b.txt"])
    }

    @Test func aMarkedFolderIsNotCopiedIntoItself() throws {
        let s = try Sandbox()
        let file = try s.file("f/a.txt", "A")
        try s.file("f/backup/old.txt", "O")
        let folder = s.root.appendingPathComponent("f")
        // "backup" is marked together with the file, and is also where they should go.
        let plan = try Transfers.plan(sources: [folder.appendingPathComponent("backup"), file],
                                      destination: Location.parse("backup/", relativeTo: folder))
        let errors = Transfers.transfer(.copy, plan: plan, policy: .skip, choices: [:])
        #expect(errors.map(\.description) == ["backup: Cannot copy or move a folder into itself."])
        #expect(s.read("f/backup/a.txt") == "A")
        #expect(!s.exists("f/backup/backup"))
    }

    // MARK: - What the answer means

    @Test func theAnswerIsANameForOneFileAndAFolderForSeveralOrWithASlash() throws {
        let s = try Sandbox()
        let (a, b) = (try s.file("f/a.txt", "A"), try s.file("f/b.txt", "B"))
        let folder = s.root.appendingPathComponent("f")
        func destination(_ input: String, _ sources: [URL], isDirectory: Bool = false) -> (target: URL, intoFolder: Bool) {
            CopyInPlace.destination(for: input, sources: sources, isDirectory: isDirectory, in: folder,
                                    siblings: ["a.txt", "b.txt", "a (2).txt"])
        }
        #expect(destination("c.txt", [a]) == (Location.parse("c.txt", relativeTo: folder), false))
        #expect(destination("backup", [a, b]) == (Location.parse("backup", relativeTo: folder), false))
        // One file with a slash at the end goes into that folder, not under that name.
        #expect(destination("backup/", [a]) == (Location.parse("backup", relativeTo: folder), true))
        // Its own name keeps both, under the name the dialog would have proposed.
        #expect(destination("a.txt", [a]) == (Location.parse("a (3).txt", relativeTo: folder), false))
        #expect(destination("./a.txt", [a]) == (Location.parse("a (3).txt", relativeTo: folder), false))
        #expect(destination("b.txt", [a]) == (Location.parse("b.txt", relativeTo: folder), false))
    }

    @Test func aSlashAtTheEndPutsOneFileIntoAFolderMadeForIt() throws {
        let s = try Sandbox()
        let source = try s.file("f/a.txt", "A")
        let folder = s.root.appendingPathComponent("f")
        let plan = try Transfers.plan(sources: [source], into: Location.parse("backup/2026/", relativeTo: folder))
        #expect(plan.map(\.target.lastPathComponent) == ["a.txt"])
        #expect(Transfers.transfer(.copy, plan: plan, policy: .skip, choices: [:]).isEmpty)
        #expect(s.read("f/backup/2026/a.txt") == "A")
        // A file of that name is no folder, and is left alone.
        #expect(throws: (any Error).self) { try Transfers.plan(sources: [source], into: folder.appendingPathComponent("a.txt")) }
        #expect(s.read("f/a.txt") == "A")
    }

    // MARK: - Another spelling of the own name, on a volume that ignores case

    /// Whether the volume of the scratch folders takes "a.txt" and "A.txt" for one name.
    private static let ignoresCase = (try? FileManager.default.temporaryDirectory
        .resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames == false

    /// Where case counts, "a.txt" and "A.txt" with one inode are two hard links: two files, and one may
    /// be overwritten with the other.
    @Test(.enabled(if: !ignoresCase))
    func whereCaseCountsHardLinksOfTheSameNameInAnotherCaseAreTwoFiles() throws {
        let s = try Sandbox()
        let source = try s.file("f/a.txt", "A")
        let link = s.root.appendingPathComponent("f/A.txt")
        try FileManager.default.linkItem(at: source, to: link)
        #expect(!Transfers.isSelf(source, link))
        #expect(try Transfers.conflicts(in: [(source, link)]).map(\.target) == [link])
    }

    /// A remote machine may ignore case too (macOS, Windows), and does not say: a path that differs
    /// only in case is taken for the file itself, so it is never removed to make room for its own copy.
    @Test func onARemoteMachineAnotherSpellingOfTheOwnNameCountsAsTheFileItself() {
        let source = URL.remote(host: "workserver", path: "/home/mira/a.txt")
        #expect(Transfers.isSelf(source, .remote(host: "workserver", path: "/home/mira/A.txt")))
        #expect(Transfers.isSelf(source, .remote(host: "workserver", path: "/home/mira/a.txt")))
        #expect(!Transfers.isSelf(source, .remote(host: "workserver", path: "/home/mira/b.txt")))
        #expect(!Transfers.isSelf(source, .remote(host: "otherserver", path: "/home/mira/A.txt")))
        #expect(!Transfers.isSelf(source, URL(fileURLWithPath: "/home/mira/A.txt")))
        let folder = URL.remote(host: "workserver", path: "/home/mira")
        let typed = CopyInPlace.destination(for: "A.TXT", sources: [source], isDirectory: false, in: folder, siblings: ["a.txt"])
        #expect(typed.target == folder.child("a (2).txt"))
    }

    @Test(.enabled(if: ignoresCase))
    func overwritingAnotherSpellingOfTheOwnNameKeepsTheFile() throws {
        let s = try Sandbox()
        let source = try s.file("f/a.txt", "A")
        let folder = s.root.appendingPathComponent("f")
        let target = Location.parse("A.txt", relativeTo: folder)
        #expect(Transfers.isSelf(source, target))
        let plan = try Transfers.plan(sources: [source], destination: target)
        #expect(try Transfers.conflicts(in: plan).isEmpty) // nothing to ask: it is the file itself
        let errors = Transfers.transfer(.copy, plan: plan, policy: .overwrite)
        #expect(errors.isEmpty, "\(errors)")
        #expect(s.read("f/a.txt") == "A" && s.read("f/A (2).txt") == "A") // kept both, like its own name
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["A (2).txt", "a.txt"])
        // The dialog's answer is read the same way.
        let typed = CopyInPlace.destination(for: "A.TXT", sources: [source], isDirectory: false, in: folder, siblings: ["a.txt"])
        #expect(typed.target.lastPathComponent == "a (2).txt")

        // A move onto it loses nothing either.
        let moved = Transfers.transfer(.move, plan: [(source, target)], policy: .overwrite)
        #expect(moved.count == 1)
        #expect(s.read("f/a.txt") == "A")
        // Another file with the same content is still another file.
        let other = try s.file("f/b.txt", "A")
        #expect(!Transfers.isSelf(source, other))
        #expect(!Transfers.isSelf(source, try s.file("g/A.txt", "A")))
    }

    @Test(.enabled(if: ignoresCase))
    func aFolderUnderAnotherSpellingOfItsNameIsNeitherOverwrittenNorCopiedIntoItself() throws {
        let s = try Sandbox()
        try s.file("f/Docs/sub/a.txt", "A")
        let file = try s.file("f/b.txt", "B")
        let folder = s.root.appendingPathComponent("f")
        let docs = folder.appendingPathComponent("Docs")

        // Onto itself, as a plan that names it directly: both are kept, no file of it is asked about or removed.
        let direct: Transfers.Plan = [(docs, folder.appendingPathComponent("docs"))]
        #expect(try Transfers.conflicts(in: direct).isEmpty)
        var errors = Transfers.transfer(.copy, plan: direct, policy: .overwrite)
        #expect(errors.isEmpty, "\(errors)")
        #expect(s.read("f/Docs/sub/a.txt") == "A" && s.read("f/docs (2)/sub/a.txt") == "A")

        // Marked together with a file and typed as where they go: not into itself, the file arrives.
        let plan = try Transfers.plan(sources: [docs, file], destination: Location.parse("docs/", relativeTo: folder))
        errors = Transfers.transfer(.copy, plan: plan, policy: .overwrite)
        #expect(errors.map(\.description) == ["Docs: Cannot copy or move a folder into itself."])
        #expect(s.read("f/Docs/b.txt") == "B" && s.read("f/Docs/sub/a.txt") == "A")
        #expect(!s.exists("f/Docs/Docs"))
        // The dialog's answer for the folder alone: a copy next to it.
        let typed = CopyInPlace.destination(for: "docs", sources: [docs], isDirectory: true, in: folder, siblings: ["Docs", "docs (2)"])
        #expect(typed.target.lastPathComponent == "Docs (3)" && !typed.intoFolder)
    }
}
