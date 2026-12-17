import Foundation
import Testing
@testable import TotalishCore

// MARK: - Locations inside an archive

@Test func archiveLocationKnowsItsFileAndInnerPath() {
    let file = URL(fileURLWithPath: "/Users/mira/My Files/büro #1?.zip")
    let top = URL.archive(file)
    #expect(top.isArchive && !top.isRemote && top.needsLocalCopy)
    #expect(top.archiveFile.path == file.path)
    #expect(top.archivePath == "")
    #expect(top.lastPathComponent == "büro #1?.zip")

    let inner = top.child("docs").child("a b%20.txt")
    #expect(inner == .archive(file, path: "docs/a b%20.txt"))
    #expect(inner.archiveFile.path == file.path)
    #expect(inner.archivePath == "docs/a b%20.txt")
    #expect(inner.lastPathComponent == "a b%20.txt")
    #expect(inner.displayPath == "/Users/mira/My Files/büro #1?.zip/docs/a b%20.txt")
    #expect(inner.parentDirectory == top.child("docs"))
    #expect(inner.parentDirectory?.parentDirectory == top)
}

@Test func archiveTopLevelLeadsBackToItsFolder() {
    let top = URL.archive(URL(fileURLWithPath: "/tmp/x/a.tar.gz"))
    #expect(top.parentDirectory?.isFileURL == true)
    #expect(top.parentDirectory?.path == "/tmp/x")
    #expect(top.diskFolder.path == "/tmp/x")
    #expect(top.child("deep").child("er").diskFolder.path == "/tmp/x")
    // What Backspace puts the cursor on: the archive's own name.
    #expect(top.lastPathComponent == "a.tar.gz")
}

@Test func pathsTypedInsideAnArchiveAreRelativeToItsFolder() {
    let inside = URL.archive(URL(fileURLWithPath: "/tmp/x/a.zip"), path: "docs")
    #expect(Location.parse("out", relativeTo: inside).path == "/tmp/x/out")
    #expect(Location.parse("/var/log", relativeTo: inside).path == "/var/log")
    #expect(Location.parse("workserver:/srv", relativeTo: inside) == .remote(host: "workserver", path: "/srv"))
}

@Test func recognisesArchivesByName() {
    for name in ["a.zip", "A.ZIP", "b.tar", "c.tar.gz", "c.tgz", "d.tar.bz2", "d.tbz", "e.tar.xz", "e.txz", "f.7z",
                 "my archive (2).tar.gz"] {
        #expect(Archive.isArchive(name), "\(name)")
    }
    for name in ["a.txt", "zip", ".zip", "a.zip.txt", "a.gz", "a.docx", "", "tar"] {
        #expect(!Archive.isArchive(name), "\(name)")
    }
}

// MARK: - Parsing tar's listing

private let june2026 = Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12))!

@Test func parsesTarListing() {
    let entries = ArchiveListing.parse("""
        drwxr-xr-x  0 501    20          0 Jun  1 10:00 ./
        -rw-r--r--  0 501    20         12 Jun  1 10:05 ./read me.txt
        drwxr-xr-x  0 501    20          0 Jun  1 10:00 ./docs/
        -rw-r--r--  0 501    20    1234567 Jul 22  2024 ./docs/sub/übung 1.pdf
        lrwxr-xr-x  0 501    20          0 Jun  1 10:00 ./docs/latest -> sub/übung 1.pdf
        hrw-r--r--  0 501    20          0 Jun  1 10:00 ./docs/twin link to ./read me.txt
        tar: Removing leading '/' from member names
        """, now: june2026)
    #expect(Set(entries.keys) == ["read me.txt", "docs", "docs/sub", "docs/sub/übung 1.pdf", "docs/latest", "docs/twin"])

    let readme = entries["read me.txt"]!
    #expect(readme.member == "./read me.txt" && !readme.isDirectory && readme.size == 12 && !readme.isDateOnly)
    #expect(Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: readme.modified!)
        == DateComponents(year: 2026, month: 6, day: 1, hour: 10, minute: 5))

    let pdf = entries["docs/sub/übung 1.pdf"]!
    #expect(pdf.size == 1_234_567 && pdf.isDateOnly)
    #expect(Calendar.current.component(.year, from: pdf.modified!) == 2024)

    #expect(entries["docs"]!.isDirectory && entries["docs"]!.member == "./docs")
    // A folder the archive doesn't list, only files in it.
    #expect(entries["docs/sub"]!.isDirectory && entries["docs/sub"]!.modified == nil)
    #expect(entries["docs/latest"]!.isSymlink && !entries["docs/latest"]!.isDirectory)
    #expect(entries["docs/twin"]!.member == "./docs/twin" && entries["docs/twin"]!.linkTarget == "./read me.txt")
    #expect(entries["read me.txt"]!.linkTarget == nil && !entries["read me.txt"]!.isRepeated)
}

@Test func parsesNamesThatLookLikeColumnsAndFoldersThatAreNotListed() {
    let entries = ArchiveListing.parse("""
        -rw-r--r--  0 501    0           2 Jun  1 10:00 a b.txt
        -rw-r--r--  0 0      0          77 Jun  1 10:00 deep/er/5 Jun  1 10:00 x
        drwxr-xr-x  0 501    0           0 Jun  1 10:00 empty/
        """, now: june2026)
    #expect(entries["a b.txt"]?.size == 2)
    #expect(entries["deep/er/5 Jun  1 10:00 x"]?.size == 77)
    #expect(entries["deep"]?.isDirectory == true && entries["deep/er"]?.isDirectory == true)
    #expect(entries["empty"]?.isDirectory == true && entries["empty"]?.member == "empty")
}

@Test func listingKeepsToFilesFoldersAndLinksWithPlainNames() {
    let entries = ArchiveListing.parse(#"""
        -rw-r--r--  0 501    20          1 Jun  1 10:00 plain.txt
        prw-r--r--  0 501    20          0 Jun  1 10:00 pipe
        crw-r--r--  0 501    20        0,0 Jun  1 10:00 character device
        brw-r--r--  0 501    20        0,0 Jun  1 10:00 block device
        srw-r--r--  0 501    20          0 Jun  1 10:00 socket
        -rw-r--r--  0 501    20          2 Jun  1 10:00 a\n!touch INJECTED\n/f.txt
        -rw-r--r--  0 501    20          2 Jun  1 10:00 a\rb
        -rw-r--r--  0 501    20          3 Jun  1 10:00 tab\there
        -rw-r--r--  0 501    20          3 Jun  1 10:00 esc\033[31mred
        -rw-r--r--  0 501    20          3 Jun  1 10:00 del\177
        -rw-r--r--  0 501    20          2 Jun  1 10:00 back\\nslash
        -rw-r--r--  0 mira   staff       5 Jun  1 10:00 owner by name.txt
        -rw-r--r--  0 u 5 Jan  1 10:00 FAKE   staff       1 Jun  1 10:00 shadowed.txt
        -rw-r--r--  0 501    20          5 Jun  1 10:00 twice
        -rw-r--r--  0 501    20         14 Jun  1 10:00 twice
        """#, now: june2026)
    // Nothing of a name with a control character is listed, also not the folders on its way.
    #expect(Set(entries.keys) == ["plain.txt", #"back\nslash"#, "twice"])
    // The last of a repeated name counts.
    #expect(entries["twice"]!.size == 14 && entries["twice"]!.isRepeated && !entries["plain.txt"]!.isRepeated)
}

/// tar leaves the year out within half a year of now in either direction.
@Test func datesWithoutAYearMayLieAhead() {
    let december = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 1, minute: 27))!
    let entries = ArchiveListing.parse("""
        -rw-r--r--  0 501    20          1 Mar  7 01:17 in three months
        -rw-r--r--  0 501    20          1 Dec  9 04:17 in two days
        -rw-r--r--  0 501    20          1 Dec  7 04:17 in three hours
        -rw-r--r--  0 501    20          1 Dec  6 23:17 two hours ago
        -rw-r--r--  0 501    20          1 Jun 15 10:00 in summer
        -rw-r--r--  0 501    20          1 Jan  5 10:00 in january
        -rw-r--r--  0 501    20          1 Mar  7  2026 nine months ago
        """, now: december)
    func day(_ name: String) -> DateComponents {
        Calendar.current.dateComponents([.year, .month, .day, .hour], from: entries[name]!.modified!)
    }
    #expect(day("in three months") == DateComponents(year: 2027, month: 3, day: 7, hour: 1))
    #expect(day("in two days") == DateComponents(year: 2026, month: 12, day: 9, hour: 4))
    #expect(day("in three hours") == DateComponents(year: 2026, month: 12, day: 7, hour: 4))
    #expect(day("two hours ago") == DateComponents(year: 2026, month: 12, day: 6, hour: 23))
    #expect(day("in summer") == DateComponents(year: 2026, month: 6, day: 15, hour: 10))
    #expect(day("in january") == DateComponents(year: 2027, month: 1, day: 5, hour: 10))
    #expect(day("nine months ago") == DateComponents(year: 2026, month: 3, day: 7, hour: 0))
}

@Test func listingSkipsWhatIsNotAnEntry() {
    #expect(ArchiveListing.parse("").isEmpty)
    #expect(ArchiveListing.parse("tar: Error opening archive: Unrecognized archive format\n").isEmpty)
    // The top level itself, and names that would lead out of the archive.
    let entries = ArchiveListing.parse("""
        drwxr-xr-x  0 501    20          0 Jun  1 10:00 ./
        -rw-r--r--  0 501    20          1 Jun  1 10:00 ../escape.txt
        -rw-r--r--  0 501    20          1 Jun  1 10:00 /abs/olute.txt
        """, now: june2026)
    #expect(Set(entries.keys) == ["abs", "abs/olute.txt"])
    #expect(entries["abs/olute.txt"]?.member == "/abs/olute.txt")
}

@Test func unescapesWhatTarEscapes() {
    #expect(ArchiveListing.unescape("plain name.txt") == "plain name.txt")
    #expect(ArchiveListing.unescape(#"back\\slash"#) == #"back\slash"#)
    #expect(ArchiveListing.unescape(#"new\nline\ttab"#) == "new\nline\ttab")
    #expect(ArchiveListing.unescape(#"a\314\210"#) == "a\u{308}") // bytes that weren't text in tar's locale
    #expect(ArchiveListing.unescape(#"trailing\"#) == #"trailing\"#)
}

// MARK: - Real archives

/// Folders packed with the system tools, the way archives arrive from elsewhere.
private struct Fixture {
    let s = try! Sandbox()
    let source: URL

    static let names = ["read me.txt", "docs/sub/übung 1.pdf", "docs/st*r[1]?.txt", "docs/^caret", "docs/-dash",
                        "docs/@at", #"docs/back\slash"#, ".hidden", "it's \"quoted\" & $HOME.txt"]

    init() throws {
        source = try s.dir("source")
        for name in Self.names { try s.file("source/" + name, "content of " + name) }
        _ = try s.dir("source/empty")
    }

    /// `zip -r` stores names relative to the folder; `tar` is given "." and stores "./name".
    func archive(_ name: String) throws -> URL {
        let url = s.root.appendingPathComponent(name)
        let process = Process()
        process.currentDirectoryURL = source
        if name.hasSuffix(".zip") {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            process.arguments = ["-q", "-r", url.path, "."]
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            process.arguments = ["-a", "-cf", url.path, "."]
        }
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return url
    }
}

@Test(arguments: ["a.zip", "a.tar", "a.tar.gz", "a.tgz", "a.tar.bz2", "a.tar.xz", "a.7z"])
func browsesArchivesIncludingNestedFolders(name: String) throws {
    let f = try Fixture()
    let top = URL.archive(try f.archive(name))

    let listed = try Archive.list(top, showHidden: false)
    #expect(listed.map(\.name) == ["..", "docs", "empty", "it's \"quoted\" & $HOME.txt", "read me.txt"])
    #expect(listed[0].isParentLink && listed[0].url.path == f.s.root.path)
    #expect(listed[1].isDirectory && listed[1].url == top.child("docs"))
    #expect(listed[4].size == Int64("content of read me.txt".utf8.count))
    #expect(abs(listed[4].modified!.timeIntervalSinceNow) < 120)
    #expect(try Archive.list(top, showHidden: true).map(\.name).contains(".hidden"))

    let docs = try Archive.list(top.child("docs"), showHidden: false)
    #expect(docs.map(\.name) == ["..", "sub", "-dash", "@at", "^caret", #"back\slash"#, "st*r[1]?.txt"])
    #expect(docs[0].url == top)

    let sub = try Archive.list(top.child("docs").child("sub"), showHidden: false)
    #expect(sub.map(\.name) == ["..", "übung 1.pdf"])
    #expect(sub[0].url == top.child("docs"))
    #expect(try Archive.list(top.child("empty"), showHidden: false).map(\.name) == [".."])

    #expect(throws: (any Error).self) { try Archive.list(top.child("nope"), showHidden: false) }
    #expect(throws: (any Error).self) { try Archive.list(top.child("read me.txt"), showHidden: false) }
}

@Test func sortsAnArchiveListingLikeAFolder() throws {
    let f = try Fixture()
    let top = URL.archive(try f.archive("a.zip"))
    let bySize = try Archive.list(top, showHidden: false, sort: FileSortOrder(key: .size, ascending: false))
    #expect(bySize.map(\.name) == ["..", "empty", "docs", "it's \"quoted\" & $HOME.txt", "read me.txt"])
    let byName = try Archive.list(top, showHidden: false, sort: FileSortOrder(key: .name, ascending: false))
    #expect(byName.map(\.name) == ["..", "empty", "docs", "read me.txt", "it's \"quoted\" & $HOME.txt"])
}

@Test func whatIsNotAnArchiveCannotBeOpened() throws {
    let s = try Sandbox()
    let junk = try s.file("junk.zip", "this is no archive")
    #expect(throws: (any Error).self) { try Archive.list(.archive(junk), showHidden: false) }
    #expect(throws: (any Error).self) {
        try Archive.list(.archive(s.root.appendingPathComponent("missing.zip")), showHidden: false)
    }
}

@Test func aChangedArchiveIsReadAgain() throws {
    let f = try Fixture()
    let file = try f.archive("a.zip")
    #expect(try Archive.list(.archive(file), showHidden: false).count == 5)
    try FileManager.default.removeItem(at: file)
    try f.s.file("source/new and big.txt", String(repeating: "more ", count: 1000))
    _ = try f.archive("a.zip")
    #expect(try Archive.list(.archive(file), showHidden: false).map(\.name).contains("new and big.txt"))
}

// MARK: - Copying out of an archive

@Test(arguments: ["a.zip", "a.tar.gz"])
func copiesFilesAndFoldersOutOfAnArchive(name: String) throws {
    let f = try Fixture()
    let top = URL.archive(try f.archive(name))
    let target = try f.s.dir("out")
    let progress = TransferProgress()
    let plan = try Transfers.plan(sources: [top.child("docs"), top.child("read me.txt"), top.child("empty")],
                                  destination: target)
    let errors = Transfers.transfer(.copy, plan: plan, policy: .skip, progress: progress)
    #expect(errors.isEmpty, "\(errors)")

    for name in Fixture.names where name != ".hidden" && !name.hasPrefix("it's") {
        #expect(f.s.read("out/" + name) == "content of " + name, "\(name)")
    }
    #expect(f.s.exists("out/empty"))
    #expect(!f.s.exists("out/.hidden"))
    // Nothing of the unpacking is left next to the files.
    #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).sorted() == ["docs", "empty", "read me.txt"])
    #expect(try FileManager.default.contentsOfDirectory(atPath: target.appendingPathComponent("docs").path).count == 6)
    let total = Int64(Fixture.names.filter { $0.hasPrefix("docs/") || $0 == "read me.txt" }
        .reduce(0) { $0 + "content of \($1)".utf8.count })
    #expect(progress.snapshot.totalBytes == total && progress.snapshot.doneBytes == total)
    // The file keeps the date it has in the archive.
    let date = try FileManager.default.attributesOfItem(atPath: target.appendingPathComponent("read me.txt").path)[.modificationDate] as! Date
    #expect(abs(date.timeIntervalSinceNow) < 120)
}

@Test func copiesOneFileOutUnderAnotherName() throws {
    let f = try Fixture()
    let top = URL.archive(try f.archive("a.tgz"))
    let target = f.s.root.appendingPathComponent("renamed copy.txt")
    let plan = try Transfers.plan(sources: [top.child("docs").child("sub").child("übung 1.pdf")], destination: target)
    #expect(Transfers.transfer(.copy, plan: plan, policy: .skip).isEmpty)
    #expect(f.s.read("renamed copy.txt") == "content of docs/sub/übung 1.pdf")
}

@Test func copyOutOfAnArchiveRespectsExistingFiles() throws {
    let f = try Fixture()
    let top = URL.archive(try f.archive("a.zip"))
    try f.s.file("out/read me.txt", "mine")
    try f.s.file("out/docs/-dash", "mine too")
    let plan = try Transfers.plan(sources: [top.child("read me.txt"), top.child("docs")], destination: try f.s.dir("out"))

    let conflicts = try Transfers.conflicts(in: plan)
    #expect(Set(conflicts.map(\.target.lastPathComponent)) == ["read me.txt", "-dash"])
    #expect(conflicts.allSatisfy { $0.source.url.isArchive })

    let choices = Transfers.resolve(conflicts) { conflict, _ in
        (conflict.target.lastPathComponent == "-dash" ? .overwrite : .rename, false)
    }
    #expect(Transfers.transfer(.copy, plan: plan, policy: .skip, choices: choices).isEmpty)
    #expect(f.s.read("out/read me.txt") == "mine")
    #expect(f.s.read("out/read me (2).txt") == "content of read me.txt")
    #expect(f.s.read("out/docs/-dash") == "content of docs/-dash")
    #expect(f.s.read("out/docs/sub/übung 1.pdf") == "content of docs/sub/übung 1.pdf")
}

@Test func archivesOtherThanZipAreReadOnly() throws {
    let f = try Fixture()
    let file = try f.archive("a.tar.gz")
    let top = URL.archive(file)
    let before = try Data(contentsOf: file)
    let local = try f.s.file("new.txt", "new")

    let into = Transfers.transfer(.copy, plan: [(local, top.child("new.txt"))], policy: .overwrite)
    #expect(into.count == 1 && into[0].message.contains("read-only"))
    let out = Transfers.transfer(.move, plan: [(top.child("read me.txt"), f.s.root.appendingPathComponent("moved.txt"))],
                                 policy: .overwrite)
    #expect(out.count == 1 && out[0].message.contains("not moved"))

    // Nothing is deleted from one either, and it is not compared or synchronized with a folder
    // (⇧F2 and ⌃S are switched off by this), which could ask for both.
    let deleted = Transfers.delete([top.child("read me.txt")])
    #expect(deleted.count == 1 && deleted[0].message.contains("read-only"))
    let folder = try f.s.dir("other")
    #expect(!DirectoryCompare.canCompare(top, folder) && !DirectoryCompare.canCompare(folder, top.child("docs")))
    #expect(!DirectoryCompare.canCompare(top.child("docs"), top.child("empty")))
    #expect(DirectoryCompare.canCompare(f.source, folder))

    #expect(!f.s.exists("moved.txt") && f.s.exists("new.txt"))
    #expect(try Data(contentsOf: file) == before)
}

@Test func unpacksASingleFileForViewing() throws {
    let f = try Fixture()
    let top = URL.archive(try f.archive("a.tar.gz"))
    let folder = try f.s.dir("view")
    try Archive.extract(top.child("it's \"quoted\" & $HOME.txt"), to: folder.appendingPathComponent("it's \"quoted\" & $HOME.txt"))
    #expect(f.s.read("view/it's \"quoted\" & $HOME.txt") == "content of it's \"quoted\" & $HOME.txt")
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
    #expect(throws: (any Error).self) {
        try Archive.extract(top.child("gone.txt"), to: folder.appendingPathComponent("gone.txt"))
    }
}

// MARK: - Packing

@Test func packedArchivesAreNamedZip() {
    func name(_ typed: String) -> String { Archive.zipTarget(URL(fileURLWithPath: "/tmp/" + typed)).lastPathComponent }
    #expect(name("notes") == "notes.zip")
    #expect(name("notes.zip") == "notes.zip")
    #expect(name("Backup.ZIP") == "Backup.ZIP")
    #expect(name("v1.2") == "v1.2.zip")
    #expect(name("old.tar.gz") == "old.tar.gz.zip") // a zip whatever the name: no format by ending
}

/// Always a zip, whatever the name looks like.
@Test(arguments: ["packed.zip", "Backup.ZIP", "packed.tar.gz"])
func packsMarkedEntriesIntoANewArchive(name: String) throws {
    let f = try Fixture()
    try f.s.file("source/-Coption", "dash c")
    try f.s.file("source/@include", "at")
    // Extended attributes must not turn up as "._" members.
    #expect(setxattr(f.source.appendingPathComponent("read me.txt").path, "com.example.note", "hello", 5, 0, 0) == 0)
    let target = try f.s.dir("other panel").appendingPathComponent(name)
    let sources = ["docs", "read me.txt", "-Coption", "@include", "empty"].map { f.source.appendingPathComponent($0) }
    let progress = TransferProgress()
    let errors = Archive.pack(sources, to: target, progress: progress)
    #expect(errors.isEmpty, "\(errors)")
    #expect(try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path) == [name])

    #expect(try FileHandle(forReadingFrom: target).read(upToCount: 2) == Data("PK".utf8))

    // Read back as the zip it is, whatever its name says.
    let zip = f.s.root.appendingPathComponent("read back.zip")
    try FileManager.default.copyItem(at: target, to: zip)
    let top = URL.archive(zip)
    #expect(try Archive.list(top, showHidden: true).map(\.name) == ["..", "docs", "empty", "-Coption", "@include", "read me.txt"])
    #expect(try Archive.list(top.child("docs").child("sub"), showHidden: true).map(\.name) == ["..", "übung 1.pdf"])
    let packed = Fixture.names.filter { $0.hasPrefix("docs/") || $0 == "read me.txt" }.map { "content of " + $0 } + ["dash c", "at"]
    let total = Int64(packed.reduce(0) { $0 + $1.utf8.count })
    #expect(progress.snapshot.totalBytes == total && progress.snapshot.doneBytes == total)

    // And back out again.
    let out = try f.s.dir("out")
    let plan = try Transfers.plan(sources: try Archive.list(top, showHidden: true).dropFirst().map(\.url), destination: out)
    #expect(Transfers.transfer(.copy, plan: plan, policy: .skip).isEmpty)
    #expect(f.s.read("out/docs/sub/übung 1.pdf") == "content of docs/sub/übung 1.pdf")
    #expect(f.s.read("out/docs/st*r[1]?.txt") == "content of docs/st*r[1]?.txt")
    #expect(f.s.read("out/-Coption") == "dash c" && f.s.read("out/@include") == "at")
    #expect(f.s.exists("out/empty"))
}

@Test func packNeverDamagesAnExistingArchive() throws {
    let f = try Fixture()
    let target = try f.s.file("other/there.zip", "precious")
    let source = f.source.appendingPathComponent("read me.txt")

    let refused = Archive.pack([source], to: target)
    #expect(refused.count == 1 && refused[0].message.contains("exists"))
    #expect(f.s.read("other/there.zip") == "precious")

    // A pack that fails half-way leaves the old file and no partial one.
    let failed = Archive.pack([source, f.source.appendingPathComponent("vanished.txt")], to: target, replacing: true)
    #expect(failed.count == 1)
    #expect(f.s.read("other/there.zip") == "precious")
    #expect(try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path) == ["there.zip"])

    #expect(Archive.pack([source], to: target, replacing: true).isEmpty)
    #expect(try Archive.list(.archive(target), showHidden: true).map(\.name) == ["..", "read me.txt"])
}

@Test func packNeverReplacesAFolder() throws {
    let f = try Fixture()
    try f.s.file("other/folder.zip/keep/data.txt", "precious")
    let target = f.s.root.appendingPathComponent("other/folder.zip")
    for replacing in [true, false] {
        let errors = Archive.pack([f.source.appendingPathComponent("read me.txt")], to: target, replacing: replacing)
        #expect(errors.count == 1 && errors[0].message.contains("folder"), "\(errors)")
        #expect(f.s.read("other/folder.zip/keep/data.txt") == "precious")
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path) == ["folder.zip"])
    }
}

@Test func aFolderInAnArchiveHasTheSizeOfItsFiles() throws {
    let f = try Fixture()
    let top = URL.archive(try f.archive("a.tar.gz"))
    let docs = Fixture.names.filter { $0.hasPrefix("docs/") }.reduce(0) { $0 + "content of \($1)".utf8.count }
    #expect(try FolderSize.measure(top.child("docs")) == Int64(docs))
    #expect(try FolderSize.measure(top.child("empty")) == 0)
}

@Test func packRefusesAnArchiveInsideWhatItPacks() throws {
    let f = try Fixture()
    let errors = Archive.pack([f.source.appendingPathComponent("docs")],
                              to: f.source.appendingPathComponent("docs/sub/self.zip"))
    #expect(errors.count == 1 && errors[0].message.contains("into itself"))
    #expect(!f.s.exists("source/docs/sub/self.zip"))
    #expect(Archive.pack([], to: f.s.root.appendingPathComponent("nothing.zip")).isEmpty)
    #expect(!f.s.exists("nothing.zip"))
}

// MARK: - Pause, cancel and remote targets

/// One at a time: these catch tar in the middle of a big file, or use the sftp loopback
/// (`SFTP.loopbackUsers`, a local sftp-server process instead of ssh).
@Suite(.serialized) final class ArchiveTransferTests {
    private static let size = 192 * 1_048_576

    init() {
        SFTP.loopbackUsers.withLock { $0 += 1 }
    }

    deinit {
        SFTP.loopbackUsers.withLock { $0 -= 1 }
    }

    /// A gzipped tar of a small file followed by a big one of random bytes, which takes tar a moment to unpack.
    private func bigArchive(in s: Sandbox) throws -> (archive: URL, big: URL) {
        let source = try s.dir("src")
        try s.file("src/a small one.txt", "small")
        let big = source.appendingPathComponent("big ünïcode.bin")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let out = try FileHandle(forWritingTo: big)
        var block = Data((0..<1_048_576).map { _ in UInt8.random(in: 0...255) })
        for index in 0..<Self.size / 1_048_576 {
            block[0] = UInt8(index)
            try out.write(contentsOf: block)
        }
        try out.close()
        let archive = s.root.appendingPathComponent("big.tar.gz")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["--options", "gzip:compression-level=1", "-czf", archive.path, "-C", source.path,
                             "a small one.txt", big.lastPathComponent]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return (archive, big)
    }

    /// Bytes unpacked so far: what tar has written into its hidden folder in `folder`.
    private func unpacked(in folder: URL) -> Int64 {
        let fm = FileManager.default
        guard let staging = (try? fm.contentsOfDirectory(atPath: folder.path))?.first(where: { $0.hasPrefix(".tc-extract-") }),
              let files = fm.enumerator(at: folder.appendingPathComponent(staging), includingPropertiesForKeys: [.fileSizeKey])
        else { return 0 }
        return files.reduce(0) { $0 + Int64((try? ($1 as? URL)?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    private func start(_ plan: Transfers.Plan, _ progress: TransferProgress) -> DispatchSemaphore {
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            #expect(Transfers.transfer(.copy, plan: plan, policy: .skip, progress: progress).isEmpty)
            finished.signal()
        }
        return finished
    }

    private func waitForMidFile(in folder: URL) {
        let deadline = Date().addingTimeInterval(30)
        while unpacked(in: folder) < 4_000_000, Date() < deadline { usleep(500) }
    }

    @Test func copyOutOfAnArchivePausesAndCancelsMidFile() throws {
        let s = try Sandbox()
        let (archive, big) = try bigArchive(in: s)
        let top = URL.archive(archive)
        let sources = [top.child("a small one.txt"), top.child(big.lastPathComponent)]

        // Paused in the big file: tar stands still, and carries on when resumed.
        let paused = try s.dir("paused")
        var progress = TransferProgress()
        var finished = start(try Transfers.plan(sources: sources, destination: paused), progress)
        waitForMidFile(in: paused)
        progress.pause()
        Thread.sleep(forTimeInterval: 0.3)
        let arrived = unpacked(in: paused)
        #expect(arrived >= 4_000_000 && arrived < Int64(Self.size), "paused at \(arrived) bytes")
        Thread.sleep(forTimeInterval: 0.5)
        #expect(unpacked(in: paused) == arrived)
        #expect(finished.wait(timeout: .now()) == .timedOut)
        #expect(s.read("paused/a small one.txt") == "small") // complete files are in place already
        #expect(!s.exists("paused/" + big.lastPathComponent))
        progress.resume()
        #expect(finished.wait(timeout: .now() + 60) == .success)
        #expect(try Data(contentsOf: paused.appendingPathComponent(big.lastPathComponent), options: .alwaysMapped)
            == Data(contentsOf: big, options: .alwaysMapped))
        #expect(progress.snapshot.doneBytes == Int64(Self.size + 5) && progress.snapshot.totalBytes == Int64(Self.size + 5))
        #expect(try FileManager.default.contentsOfDirectory(atPath: paused.path).count == 2)

        // Cancelled in the big file: the finished file stays, nothing of the big one or of the unpacking does.
        let cancelled = try s.dir("cancelled")
        progress = TransferProgress()
        finished = start(try Transfers.plan(sources: sources, destination: cancelled), progress)
        waitForMidFile(in: cancelled)
        progress.cancel()
        #expect(finished.wait(timeout: .now() + 60) == .success)
        #expect(try FileManager.default.contentsOfDirectory(atPath: cancelled.path) == ["a small one.txt"])
        #expect(progress.snapshot.doneBytes < progress.snapshot.totalBytes)

        // Cancelled while paused.
        let both = try s.dir("both")
        progress = TransferProgress()
        finished = start(try Transfers.plan(sources: sources, destination: both), progress)
        waitForMidFile(in: both)
        progress.pause()
        Thread.sleep(forTimeInterval: 0.3)
        progress.cancel()
        #expect(finished.wait(timeout: .now() + 60) == .success)
        #expect(try FileManager.default.contentsOfDirectory(atPath: both.path) == ["a small one.txt"])
    }

    @Test func packCancelledMidFileLeavesNothing() throws {
        let s = try Sandbox()
        let (_, big) = try bigArchive(in: s)
        let target = try s.dir("other").appendingPathComponent("packed.zip")
        let progress = TransferProgress()
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            #expect(Archive.pack([big], to: target, progress: progress).isEmpty)
            finished.signal()
        }
        let folder = target.deletingLastPathComponent()
        let deadline = Date().addingTimeInterval(30)
        func written() -> Int {
            let partial = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.first ?? ""
            return ((try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(partial).path))?[.size] as? Int) ?? 0
        }
        while written() < 4_000_000, Date() < deadline { usleep(500) }
        #expect(written() < Self.size)
        progress.cancel()
        #expect(finished.wait(timeout: .now() + 60) == .success)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    /// Out of an archive to another machine: unpacked on this Mac, then uploaded.
    @Test func copiesOutOfAnArchiveToARemoteFolder() throws {
        let s = try Sandbox()
        for name in ["docs/sub/übung 1.pdf", "docs/it's a 'quoted' name.txt", "read me.txt"] {
            try s.file("src/" + name, "content of " + name)
        }
        _ = try s.dir("src/docs/empty")
        let archive = s.root.appendingPathComponent("a.zip")
        #expect(Archive.pack([s.root.appendingPathComponent("src/docs"), s.root.appendingPathComponent("src/read me.txt")],
                             to: archive).isEmpty)
        let top = URL.archive(archive)
        let target = URL.remote(host: SFTP.loopbackHost, path: try s.dir("remote").path)
        let progress = TransferProgress()
        let plan = try Transfers.plan(sources: [top.child("docs"), top.child("read me.txt")], destination: target)
        let errors = Transfers.transfer(.copy, plan: plan, policy: .skip, progress: progress)
        #expect(errors.isEmpty, "\(errors)")
        #expect(s.read("remote/docs/sub/übung 1.pdf") == "content of docs/sub/übung 1.pdf")
        #expect(s.read("remote/docs/it's a 'quoted' name.txt") == "content of docs/it's a 'quoted' name.txt")
        #expect(s.read("remote/read me.txt") == "content of read me.txt")
        #expect(s.exists("remote/docs/empty"))
        // Every byte is unpacked and then sent.
        let bytes = Int64(["docs/sub/übung 1.pdf", "docs/it's a 'quoted' name.txt", "read me.txt"]
            .reduce(0) { $0 + "content of \($1)".utf8.count })
        #expect(progress.snapshot.totalBytes == 2 * bytes && progress.snapshot.doneBytes == 2 * bytes)
        // Both marked entries came out of the archive in one pass.
        #expect(Archive.passes.withLock { $0[archive.path] } == 1)

        // An existing remote file is a conflict like any other.
        let conflicts = try Transfers.conflicts(in: plan)
        #expect(conflicts.count == 3)
    }

    // MARK: - Names with line breaks (an sftp batch is read line by line, and "!command" runs on this Mac)

    /// `src/top` with `ok.txt` and a folder whose name, put into an sftp batch, would continue on a line
    /// of its own with "!touch $TC_INJECTED", which creates `INJECTED` in the sandbox.
    private func treeWithACommandInAName(in s: Sandbox) throws -> URL {
        setenv("TC_INJECTED", s.root.appendingPathComponent("INJECTED").path, 1) // a name cannot hold the "/" of a path
        try s.file("src/top/x\n!touch $TC_INJECTED\n/f.txt", "f")
        try s.file("src/top/ok.txt", "ok")
        return s.root.appendingPathComponent("src/top")
    }

    @Test func aFolderNameWithALineBreakIsRefusedAndRunsNothing() throws {
        let s = try Sandbox()
        let top = try treeWithACommandInAName(in: s)
        let target = URL.remote(host: SFTP.loopbackHost, path: try s.dir("remote").path)
        let errors = Transfers.transfer(.copy, plan: [(top, target.child("top"))], policy: .skip)
        #expect(errors.count == 1 && errors.first?.message.contains("line break") == true, "\(errors)")
        #expect(!s.exists("INJECTED"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty) // nothing was sent

        // The same for a move, and for every other command that names a path.
        #expect(Transfers.transfer(.move, plan: [(top, target.child("top"))], policy: .skip).count == 1)
        #expect(s.exists("src/top/ok.txt") && !s.exists("INJECTED"))
        let evil = target.child("a\n!touch $TC_INJECTED\n")
        #expect(throws: SFTPError.self) { try SFTP.makeDirectory(evil) }
        #expect(throws: SFTPError.self) { try SFTP.list(evil, showHidden: true) }
        #expect(throws: SFTPError.self) { try SFTP.listTree(evil) }
        #expect(throws: SFTPError.self) { try SFTP.isDirectory(evil) }
        #expect(throws: SFTPError.self) { try SFTP.rename(target.child("a"), to: evil) }
        #expect(throws: SFTPError.self) { try SFTP.remove(evil, isDirectory: false) }
        #expect(throws: SFTPError.self) { try SFTP.remove(evil, isDirectory: true) }
        #expect(throws: SFTPError.self) { try SFTP.download(evil, to: s.root.appendingPathComponent("got")) }
        #expect(throws: SFTPError.self) { try SFTP.upload(file: top.appendingPathComponent("ok.txt"), to: evil) }
        #expect(throws: SFTPError.self) { try SFTP.quote("a\rb") }
        #expect(!s.exists("INJECTED"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
    }

    @Test func anArchiveMemberWithALineBreakInItsNameIsNotListedAndRunsNothing() throws {
        let s = try Sandbox()
        _ = try treeWithACommandInAName(in: s)
        let archive = s.root.appendingPathComponent("evil.tar")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-cf", archive.path, "-C", s.root.appendingPathComponent("src").path, "top"]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)

        let top = URL.archive(archive).child("top")
        #expect(try Archive.list(top, showHidden: true).map(\.name) == ["..", "ok.txt"])
        let target = URL.remote(host: SFTP.loopbackHost, path: try s.dir("remote").path)
        let errors = Transfers.transfer(.copy, plan: [(top, target.child("top"))], policy: .skip)
        #expect(errors.isEmpty, "\(errors)")
        #expect(!s.exists("INJECTED"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.appendingPathComponent("top").path) == ["ok.txt"])
    }

    // MARK: - Overwriting from an archive (the new file only comes at the end of the transfer)

    private func run(_ tool: String, _ arguments: [String], in folder: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    /// "Overwrite" for every existing target of `plan`.
    private func overwriteAll(_ plan: Transfers.Plan) throws -> [URL: ConflictChoice] {
        try #require(Transfers.resolve(try Transfers.conflicts(in: plan)) { _, _ in (.overwrite, true) })
    }

    @Test(arguments: [false, true])
    func overwritingFromAnArchiveThatCannotBeUnpackedKeepsTheOldFiles(remote: Bool) throws {
        let s = try Sandbox()
        try s.file("build/a.txt", "new a")
        try s.file("build/b.txt", "new b")
        try run("/usr/bin/zip", ["-q", "-P", "password", "../locked.zip", "a.txt", "b.txt"], in: s.root.appendingPathComponent("build"))
        try s.file("target/a.txt", "precious a")
        try s.file("target/b.txt", "precious b")
        let folder = s.root.appendingPathComponent("target")
        let target = remote ? URL.remote(host: SFTP.loopbackHost, path: folder.path) : folder
        let top = URL.archive(s.root.appendingPathComponent("locked.zip"))
        let plan: Transfers.Plan = ["a.txt", "b.txt"].map { (top.child($0), target.child($0)) }
        let errors = Transfers.transfer(.copy, plan: plan, policy: .skip, choices: try overwriteAll(plan))
        #expect(errors.count == 2 && errors.allSatisfy { $0.message.contains("encrypted") }, "\(errors)")
        #expect(s.read("target/a.txt") == "precious a" && s.read("target/b.txt") == "precious b")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["a.txt", "b.txt"])
    }

    @Test(arguments: [false, true])
    func overwritingFromAnArchiveReplacesTheOldFiles(remote: Bool) throws {
        let s = try Sandbox()
        try s.file("build/a.txt", "new a")
        try s.file("build/sub/b.txt", "new b")
        try run("/usr/bin/tar", ["-cf", "../fine.tar", "a.txt", "sub"], in: s.root.appendingPathComponent("build"))
        try s.file("target/a.txt", "old a, and longer")
        try s.file("target/sub/b.txt", "old b")
        let folder = s.root.appendingPathComponent("target")
        let target = remote ? URL.remote(host: SFTP.loopbackHost, path: folder.path) : folder
        let top = URL.archive(s.root.appendingPathComponent("fine.tar"))
        let plan: Transfers.Plan = ["a.txt", "sub"].map { (top.child($0), target.child($0)) }
        let errors = Transfers.transfer(.copy, plan: plan, policy: .skip, choices: try overwriteAll(plan))
        #expect(errors.isEmpty, "\(errors)")
        #expect(s.read("target/a.txt") == "new a" && s.read("target/sub/b.txt") == "new b")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["a.txt", "sub"])
    }

    @Test func overwritingFromAnArchiveCancelledMidFileKeepsWhatWasNotReplaced() throws {
        let s = try Sandbox()
        let (archive, big) = try bigArchive(in: s)
        try s.file("target/a small one.txt", "old small")
        try s.file("target/" + big.lastPathComponent, "old big")
        let target = s.root.appendingPathComponent("target")
        let top = URL.archive(archive)
        let plan: Transfers.Plan = ["a small one.txt", big.lastPathComponent].map { (top.child($0), target.child($0)) }
        let choices = try overwriteAll(plan)
        let progress = TransferProgress()
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            #expect(Transfers.transfer(.copy, plan: plan, policy: .skip, choices: choices, progress: progress).isEmpty)
            finished.signal()
        }
        waitForMidFile(in: target)
        // While the big file is being unpacked, the one it will replace is still there.
        #expect(s.read("target/" + big.lastPathComponent) == "old big")
        progress.cancel()
        #expect(finished.wait(timeout: .now() + 60) == .success)
        #expect(s.read("target/a small one.txt") == "small") // complete, so it took the old one's place
        #expect(s.read("target/" + big.lastPathComponent) == "old big")
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).sorted() == ["a small one.txt", big.lastPathComponent].sorted())

        // Cancelled before the unpacking starts: nothing is touched.
        try s.file("untouched/a small one.txt", "old small")
        let early: Transfers.Plan = [(top.child("a small one.txt"), s.root.appendingPathComponent("untouched/a small one.txt"))]
        let cancelled = TransferProgress()
        cancelled.cancel()
        _ = Transfers.transfer(.copy, plan: early, policy: .overwrite, progress: cancelled)
        #expect(s.read("untouched/a small one.txt") == "old small")
    }

    // MARK: - Symbolic links on their way to a remote machine (sftp's put would send what they point at)

    @Test(arguments: [false, true])
    func symbolicLinksAreNotSentToARemoteMachine(fromArchive: Bool) throws {
        let s = try Sandbox()
        try s.file("home/.ssh/id_key", "PRIVATE KEY")
        try s.file("home/folder/inside.txt", "inside")
        try s.file("build/top/ok.txt", "ok")
        try s.file("build/top/sub/also.txt", "also")
        let fm = FileManager.default, top = s.root.appendingPathComponent("build/top")
        try fm.createSymbolicLink(atPath: top.appendingPathComponent("notes.txt").path,
                                  withDestinationPath: s.root.appendingPathComponent("home/.ssh/id_key").path)
        try fm.createSymbolicLink(atPath: top.appendingPathComponent("a folder").path,
                                  withDestinationPath: s.root.appendingPathComponent("home/folder").path)
        try fm.createSymbolicLink(atPath: top.appendingPathComponent("zz dangling").path, withDestinationPath: "/nonexistent/zz")
        try run("/usr/bin/tar", ["-cf", "../links.tar", "top"], in: s.root.appendingPathComponent("build"))

        let source = fromArchive ? URL.archive(s.root.appendingPathComponent("links.tar")).child("top") : top
        let target = URL.remote(host: SFTP.loopbackHost, path: try s.dir("remote").path)
        let errors = Transfers.transfer(.copy, plan: [(source, target.child("top"))], policy: .skip)
        #expect(Set(errors.map(\.source.lastPathComponent)) == ["notes.txt", "a folder", "zz dangling"], "\(errors)")
        #expect(errors.count == 3 && errors.allSatisfy { $0.message.contains("Symbolic links") })
        // The other files arrive; nothing a link points at does.
        #expect(s.read("remote/top/ok.txt") == "ok" && s.read("remote/top/sub/also.txt") == "also")
        #expect(try fm.contentsOfDirectory(atPath: s.root.appendingPathComponent("remote/top").path).sorted() == ["ok.txt", "sub"])

        // On this Mac a link stays the link it is.
        let local = try s.dir("local")
        #expect(Transfers.transfer(.copy, plan: [(source, local.appendingPathComponent("top"))], policy: .skip).isEmpty)
        #expect(try fm.destinationOfSymbolicLink(atPath: local.appendingPathComponent("top/notes.txt").path)
            == s.root.appendingPathComponent("home/.ssh/id_key").path)
    }

    /// A move removes a source file only when that file was sent: a link is not, so it stays, and so
    /// does the folder it is in.
    @Test func aMoveToARemoteMachineKeepsTheLinksItCouldNotSend() throws {
        let s = try Sandbox()
        let fm = FileManager.default
        let secret = try s.file("home/secret.txt", "SECRET")
        try s.file("home/folder/in.txt", "in")
        let remote = URL.remote(host: SFTP.loopbackHost, path: try s.dir("remote").path)

        // A folder that is new at the target.
        try s.file("src/top/ok.txt", "ok")
        try s.file("src/top/sub/also.txt", "also")
        let top = s.root.appendingPathComponent("src/top")
        try fm.createSymbolicLink(atPath: top.appendingPathComponent("link.txt").path, withDestinationPath: secret.path)
        try fm.createSymbolicLink(atPath: top.appendingPathComponent("dirlink").path,
                                  withDestinationPath: s.root.appendingPathComponent("home/folder").path)
        try fm.createSymbolicLink(atPath: top.appendingPathComponent("sub/dangling").path, withDestinationPath: "/nonexistent/x")
        var errors = Transfers.transfer(.move, plan: [(top, remote.child("top"))], policy: .skip)
        #expect(errors.count == 3 && errors.allSatisfy { $0.message.contains("Symbolic links") }, "\(errors)")
        #expect(s.read("remote/top/ok.txt") == "ok" && s.read("remote/top/sub/also.txt") == "also")
        #expect(try fm.subpathsOfDirectory(atPath: top.path).sorted() == ["dirlink", "link.txt", "sub", "sub/dangling"])
        #expect(try fm.destinationOfSymbolicLink(atPath: top.appendingPathComponent("link.txt").path) == secret.path)
        #expect(try fm.subpathsOfDirectory(atPath: s.root.appendingPathComponent("remote/top").path).sorted()
            == ["ok.txt", "sub", "sub/also.txt"])

        // A single link.
        let single = s.root.appendingPathComponent("single-link")
        try fm.createSymbolicLink(atPath: single.path, withDestinationPath: secret.path)
        errors = Transfers.transfer(.move, plan: [(single, remote.child("single-link"))], policy: .skip)
        #expect(errors.count == 1 && errors[0].message.contains("Symbolic links"), "\(errors)")
        #expect(try fm.destinationOfSymbolicLink(atPath: single.path) == secret.path)
        #expect(!s.exists("remote/single-link"))

        // Merged into a folder that exists at the target.
        try s.file("src2/top/ok2.txt", "ok2")
        let top2 = s.root.appendingPathComponent("src2/top")
        try fm.createSymbolicLink(atPath: top2.appendingPathComponent("link2.txt").path, withDestinationPath: secret.path)
        errors = Transfers.transfer(.move, plan: [(top2, remote.child("top"))], policy: .skip)
        #expect(errors.count == 1 && errors[0].source.lastPathComponent == "link2.txt", "\(errors)")
        #expect(s.read("remote/top/ok2.txt") == "ok2" && !s.exists("remote/top/link2.txt"))
        #expect(try fm.contentsOfDirectory(atPath: top2.path) == ["link2.txt"])
        #expect(s.read("home/secret.txt") == "SECRET" && s.read("home/folder/in.txt") == "in")
    }

    /// A link that is not sent must not cost the remote file it was to replace.
    @Test func overwritingWithALinkKeepsTheRemoteFile() throws {
        let s = try Sandbox()
        let fm = FileManager.default
        let real = try s.file("home/real.txt", "REAL")
        let link = try s.dir("src").appendingPathComponent("report.txt")
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: real.path)
        let old = Date().addingTimeInterval(-2 * 86_400)
        for policy in [ConflictPolicy.overwrite, .overwriteIfNewer] {
            let folder = try s.dir("remote-\(policy)")
            let existing = try s.file("remote-\(policy)/report.txt", "remote precious")
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: existing.path)
            let plan = try Transfers.plan(sources: [link], destination: .remote(host: SFTP.loopbackHost, path: folder.path))
            let choices = try #require(Transfers.resolve(try Transfers.conflicts(in: plan)) { _, _ in (policy, true) })
            #expect(choices.count == 1)
            for kind in [TransferKind.copy, .move] {
                let errors = Transfers.transfer(kind, plan: plan, policy: .skip, choices: choices)
                #expect(errors.count == 1 && errors[0].message.contains("Symbolic links"), "\(errors)")
                #expect(s.read("remote-\(policy)/report.txt") == "remote precious")
                #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == real.path)
            }
        }

        // The same through Synchronize, which overwrites what the comparison saw.
        let folder = try s.dir("synced")
        let existing = try s.file("synced/report.txt", "remote precious")
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: existing.path)
        let target = URL.remote(host: SFTP.loopbackHost, path: folder.path).child("report.txt")
        let copy = DirectoryCompare.Plan.Copy(source: try #require(try Transfers.item(at: link)), target: target,
                                              existing: try #require(try Transfers.item(at: target)))
        let errors = DirectoryCompare.perform(.init(copies: [copy]), compared: Date())
        #expect(errors.count == 1 && errors[0].message.contains("Symbolic links"), "\(errors)")
        #expect(s.read("synced/report.txt") == "remote precious")
    }

    /// tar is killed in the middle of a file that is only put in place when tar is done (the target of
    /// a hard link): the part that was unpacked replaces nothing.
    @Test(arguments: [false, true])
    func aFileHeldUntilTarIsDoneReplacesNothingWhenTarDies(remote: Bool) throws {
        let s = try Sandbox()
        // bzip2, which tar takes about a second to unpack 32 MB of: time enough to find and kill it.
        let big = try s.dir("src").appendingPathComponent("big.bin")
        var block = Data((0..<1_048_576).map { _ in UInt8.random(in: 0...255) }), content = Data()
        for index in 0..<32 {
            block[0] = UInt8(index)
            content += block
        }
        try content.write(to: big)
        try FileManager.default.linkItem(at: big, to: big.deletingLastPathComponent().appendingPathComponent("link.bin"))
        let archive = s.root.appendingPathComponent("held.tar.bz2")
        try run("/usr/bin/tar", ["-cjf", archive.path, big.lastPathComponent, "link.bin"], in: big.deletingLastPathComponent())
        let names = [big.lastPathComponent, "link.bin"]
        for name in names { try s.file("target/" + name, "old " + name) }
        let folder = s.root.appendingPathComponent("target")
        let target = remote ? URL.remote(host: SFTP.loopbackHost, path: folder.path) : folder
        let plan: Transfers.Plan = names.map { (URL.archive(archive).child($0), target.child($0)) }
        let choices = try overwriteAll(plan)
        let finished = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var errors: [TransferError] = []
        DispatchQueue.global().async {
            errors = Transfers.transfer(.copy, plan: plan, policy: .skip, choices: choices)
            finished.signal()
        }
        // The tar that unpacks this archive, once it has begun the big file.
        let deadline = Date().addingTimeInterval(30)
        var pid: pid_t?
        while pid == nil, Date() < deadline {
            usleep(500)
            let pgrep = Process(), out = Pipe()
            pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
            pgrep.arguments = ["-f", "tar -xvf \(archive.path)"]
            pgrep.standardOutput = out
            try pgrep.run()
            pgrep.waitUntilExit()
            pid = pid_t(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines))
        }
        Thread.sleep(forTimeInterval: 0.2)
        kill(try #require(pid), SIGKILL)
        #expect(finished.wait(timeout: .now() + 60) == .success)
        #expect(Set(errors.map(\.source.lastPathComponent)) == Set(names), "\(errors)")
        for name in names { #expect(s.read("target/" + name) == "old " + name) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == names.sorted())
    }

    // MARK: - Remote listings (a file name with a line break reads as rows of its own)

    @Test func aRemoteNameCannotAddRowsToAListing() throws {
        let s = try Sandbox()
        let victim = try s.file("elsewhere/victim.txt", "precious")
        let folder = try s.dir("shared/project")
        try s.file("shared/project/readme.txt", "r")
        try s.file("shared/project/tab\there", "t")
        // The name's second line is a listing row for a file elsewhere on the machine.
        try s.file("shared/project/x\n-rw-r--r--    1 501      20              8 Dec  1  2020 \(victim.path)", "f")
        let remote = URL.remote(host: SFTP.loopbackHost, path: folder.path)

        let listed = try SFTP.list(remote, showHidden: true).filter { !$0.isParentLink }
        #expect(listed.allSatisfy { $0.url.parentDirectory == remote }, "\(listed.map(\.url.remotePath))")
        #expect(!listed.contains { $0.name == "victim.txt" || $0.name.contains("\t") })
        #expect(listed.contains { $0.name == "readme.txt" })
        // Below the folder the listing fails (what is left of the name is no folder), or stays inside it.
        let tree = (try? SFTP.listTree(.remote(host: SFTP.loopbackHost, path: s.root.appendingPathComponent("shared").path))) ?? []
        #expect(tree.allSatisfy { $0.url.remotePath.hasPrefix(s.root.appendingPathComponent("shared").path + "/") })

        // F8 on the folder cannot reach the file elsewhere, whatever becomes of the folder.
        _ = Transfers.delete([remote])
        #expect(s.read("elsewhere/victim.txt") == "precious")
    }
}

@Test func keepsArchiveEntriesWithMonthsNotInEnglish() {
    let entries = ArchiveListing.parse("""
        -rw-r--r--  0 501    20         12 Dez  1 10:05 rechnung.txt
        -rw-r--r--  0 501    20         12 Jun  1 10:05 june.txt
        """, now: june2026)
    #expect(entries["rechnung.txt"]?.size == 12 && entries["rechnung.txt"]?.modified == nil)
    #expect(entries["june.txt"]?.modified != nil)
}
