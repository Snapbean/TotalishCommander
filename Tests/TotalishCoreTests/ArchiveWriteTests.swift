import Foundation
import Testing
@testable import TotalishCore

// Adding to and deleting from zip archives (F5 / F6 into one, F7 and F8 inside one).

/// A zip written with the system `zip` from files in a sandbox, the way archives arrive from elsewhere.
private struct Zip {
    let s = try! Sandbox()
    let file: URL
    var top: URL { .archive(file) }

    static let names = ["read me.txt", "docs/b.txt", "docs/sub/übung 1.pdf", "docs/st*r[1]?.txt", "docs/star1.txt",
                        "docs/-dash", "docs/@at", #"docs/back\slash"#, "other/keep (1).txt"]

    /// `flags`: "-D" leaves out the entries for the folders themselves.
    /// When the packed files were last written: an hour ago, at second 20 of its minute.
    let packed = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.down) * 60 - 3600 + 20)

    init(_ names: [String] = Zip.names, flags: [String] = []) throws {
        for name in names {
            let file = try s.file("packed/" + name, "content of " + name)
            try FileManager.default.setAttributes([.modificationDate: packed], ofItemAtPath: file.path)
        }
        file = try s.dir("folder").appendingPathComponent("a.zip")
        try tool("zip", ["-q", "-r"] + flags + [file.path, "."], in: s.root.appendingPathComponent("packed"))
    }

    /// The names of the entries as the archive has them, in its order.
    var raw: [String] {
        get throws { try tool("unzip", ["-Z1", file.path]).split(separator: "\n").map(String.init) }
    }

    /// What is listed below `folder`, files and folders, sorted.
    func listed(_ folder: String = "") throws -> [String] {
        try Archive.listTree(.archive(file, path: folder)).map(\.url.archivePath).sorted()
    }

    /// How the archive stores `name`: method, sizes, date and checksum, as `unzip -v` prints them.
    func stored(_ name: String) throws -> String {
        let lines = try tool("unzip", ["-v", file.path]).split(separator: "\n")
        return String(try #require(lines.first { $0.hasSuffix("  " + name) }, "\(name) is not in the archive"))
    }

    func read(_ path: String) throws -> String {
        let out = s.root.appendingPathComponent("read-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: out) }
        try Archive.extract(.archive(file, path: path), to: out)
        return try String(contentsOf: out, encoding: .utf8)
    }

    /// What is in the folder of the archive: it alone, unless something was left behind.
    var besideIt: [String] {
        get throws { try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path) }
    }

    func copy(_ sources: [URL], to destination: URL, _ kind: TransferKind = .copy, policy: ConflictPolicy = .skip,
              progress: TransferProgress = TransferProgress()) throws -> [TransferError] {
        Transfers.transfer(kind, plan: try Transfers.plan(sources: sources, destination: destination), policy: policy,
                           progress: progress)
    }
}

@discardableResult
private func tool(_ name: String, _ arguments: [String], in directory: URL? = nil) throws -> String {
    let process = Process(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/" + name)
    process.arguments = arguments
    process.currentDirectoryURL = directory
    process.standardOutput = output
    try process.run()
    let printed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    #expect(process.terminationStatus == 0, "\(name) \(arguments)")
    return printed
}

// MARK: - Which archives, and where typed paths lead

@Test func onlyZipArchivesAreChanged() {
    #expect(Archive.isChangeable("a.zip") && Archive.isChangeable("Backup.ZIP"))
    for name in ["a.tar", "a.tar.gz", "a.tgz", "a.tar.bz2", "a.tar.xz", "a.7z", ".zip", "zip"] {
        #expect(!Archive.isChangeable(name), "\(name)")
    }
    let folder = URL(fileURLWithPath: "/tmp/x/a.zip")
    #expect(!folder.isReadOnlyArchive) // a file on disk
    #expect(!URL.archive(folder, path: "docs").isReadOnlyArchive)
    #expect(URL.archive(URL(fileURLWithPath: "/tmp/x/a.tar.gz")).isReadOnlyArchive)
}

@Test func aTargetTypedForAnArchiveStaysInsideIt() {
    let file = URL(fileURLWithPath: "/tmp/x/a.zip")
    let docs = URL.archive(file, path: "docs")
    func target(_ typed: String, from base: URL = docs) -> URL { Location.parseTarget(typed, relativeTo: base) }
    // What the copy dialog proposes for a panel inside the archive, and names typed for F7.
    #expect(target("/tmp/x/a.zip/docs/") == docs)
    #expect(target("/tmp/x/a.zip") == .archive(file))
    #expect(target("new") == docs.child("new"))
    #expect(target("new/deeper/") == docs.child("new").child("deeper"))
    #expect(target("./a/../b") == docs.child("b"))
    #expect(target("..") == .archive(file))
    #expect(target("/tmp/x/a.zip/other/x.txt") == URL.archive(file, path: "other/x.txt"))
    // ".." never stays in a path inside the archive: above its top level is the folder it is in.
    #expect(target("../..") == URL(fileURLWithPath: "/tmp/x"))
    #expect(target("../../../../etc/passwd") == URL(fileURLWithPath: "/etc/passwd"))
    #expect(target("x", from: .archive(file)) == URL.archive(file, path: "x"))
    #expect(target("../out", from: .archive(file)) == URL(fileURLWithPath: "/tmp/x/out"))
    #expect(target("/tmp/x/a.zipper/y") == URL(fileURLWithPath: "/tmp/x/a.zipper/y"))
    #expect(target("/var/log") == URL(fileURLWithPath: "/var/log"))
    #expect(target("workserver:/srv") == .remote(host: "workserver", path: "/srv"))
    // Anywhere else it is `parse`.
    let folder = URL(fileURLWithPath: "/tmp/x", isDirectory: true)
    #expect(target("a.zip/docs", from: folder) == Location.parse("a.zip/docs", relativeTo: folder))
    #expect(target("sub", from: .remote(host: "workserver", path: "/srv")) == .remote(host: "workserver", path: "/srv/sub"))
}

@Test func theCursorGoesToTheNeighbourOfWhatWasDeleted() {
    let folder = URL(fileURLWithPath: "/tmp/x", isDirectory: true)
    func item(_ name: String) -> FileItem {
        FileItem(url: folder.appendingPathComponent(name), name: name, isDirectory: false, isHidden: false, size: 0,
                 modified: nil, isParentLink: name == "..")
    }
    let items = ["..", "a", "b", "c", "d"].map(item)
    func cursor(_ deleted: String...) -> String? {
        FileCommand.cursor(afterDeleting: Set(deleted.map { folder.appendingPathComponent($0) }), from: items)
    }
    #expect(cursor("b") == "c")
    #expect(cursor("a", "c") == "d") // after the last of them
    #expect(cursor("d") == "c")
    #expect(cursor("b", "c", "d") == "a")
    #expect(cursor("a", "b", "c", "d") == nil) // only ".." is left
    #expect(cursor("gone") == nil)
}

// MARK: - Adding

@Test func addsFilesAndFoldersToAFolderInAZip() throws {
    let z = try Zip()
    let untouched = try ["read me.txt", "docs/b.txt", "docs/st*r[1]?.txt", "other/keep (1).txt"].map(z.stored)
    let names = ["new.txt", "tree/deep/er.txt", "tree/st*r[2]?.txt", "tree/-dash", "tree/@at", #"tree/back\slash"#,
                 "tree/ spaces .txt", "tree/über (2).txt", "tree/.hidden"]
    for name in names { try z.s.file("src/" + name, "new " + name) }
    _ = try z.s.dir("src/tree/empty")
    let src = z.s.root.appendingPathComponent("src")
    let progress = TransferProgress()

    let errors = try z.copy([src.appendingPathComponent("new.txt"), src.appendingPathComponent("tree")],
                            to: z.top.child("docs"), progress: progress)
    #expect(errors.isEmpty, "\(errors)")
    #expect(try z.listed("docs/tree") == (names.dropFirst().map { "docs/" + $0 } + ["docs/tree/deep", "docs/tree/empty"]).sorted())
    for name in names { #expect(try z.read("docs/" + name) == "new " + name, "\(name)") }
    // The folders arrive as entries of their own, also an empty one; the folder they went into is not written again.
    #expect(try z.raw.contains("docs/tree/empty/") && z.raw.contains("docs/tree/"))
    #expect(try z.raw.filter { $0 == "docs/" }.count == 1)
    // Every byte is collected next to the archive and then packed.
    let bytes = Int64(names.reduce(0) { $0 + "new \($1)".utf8.count })
    #expect(progress.snapshot.totalBytes == 2 * bytes && progress.snapshot.doneBytes == 2 * bytes)

    // What was in the archive is as it was, the sources are still there, and nothing is left beside the archive.
    #expect(try ["read me.txt", "docs/b.txt", "docs/st*r[1]?.txt", "other/keep (1).txt"].map(z.stored) == untouched)
    for name in Zip.names { #expect(try z.read(name) == "content of " + name, "\(name)") }
    #expect(z.s.read("src/tree/deep/er.txt") == "new tree/deep/er.txt")
    #expect(try z.besideIt == ["a.zip"])
}

@Test func addsToTheTopLevelAndUnderAnotherName() throws {
    let z = try Zip(["a.txt"], flags: ["-D"])
    let file = try z.s.file("src/one.txt", "one")
    // Into the top level under its own name, and to a name that is not there yet: copied as that.
    #expect(try z.copy([file], to: z.top).isEmpty)
    #expect(try z.copy([file], to: z.top.child("fresh").child("two.txt")).isEmpty)
    #expect(try z.listed() == ["a.txt", "fresh", "fresh/two.txt", "one.txt"])
    #expect(try z.read("fresh/two.txt") == "one")
    // Several files to a folder that is not there: it comes with them.
    let more = try z.s.file("src/more.txt", "more")
    #expect(try z.copy([file, more], to: z.top.child("both")).isEmpty)
    #expect(try z.listed("both") == ["both/more.txt", "both/one.txt"])
    #expect(try z.besideIt == ["a.zip"])
}

@Test func linksAreAddedAsLinks() throws {
    let z = try Zip(["a.txt"])
    try z.s.file("src/tree/real.txt", "real")
    try FileManager.default.createSymbolicLink(atPath: z.s.root.appendingPathComponent("src/tree/link").path,
                                               withDestinationPath: "real.txt")
    try FileManager.default.createSymbolicLink(atPath: z.s.root.appendingPathComponent("src/away").path,
                                               withDestinationPath: "/etc")
    let src = z.s.root.appendingPathComponent("src")
    #expect(try z.copy([src.appendingPathComponent("tree"), src.appendingPathComponent("away")], to: z.top).isEmpty)
    let entries = try Archive.index(of: z.file)
    #expect(entries["tree/link"]?.isSymlink == true && entries["away"]?.isSymlink == true)
    #expect(entries["away"]?.isDirectory == false) // the link, not /etc and what is in it
    #expect(try z.listed() == ["a.txt", "away", "tree", "tree/link", "tree/real.txt"])
}

@Test func existingEntriesAreAskedAboutLikeExistingFiles() throws {
    let z = try Zip()
    let kept = try z.stored("docs/-dash")
    for name in ["read me.txt", "docs/b.txt", "docs/st*r[1]?.txt", "docs/-dash", "docs/new.txt"] {
        try z.s.file("src/" + name, "mine " + name)
    }
    let src = z.s.root.appendingPathComponent("src")
    let plan = try Transfers.plan(sources: [src.appendingPathComponent("read me.txt"), src.appendingPathComponent("docs")],
                                  destination: z.top)
    // Folders merge; the four files that are there already are the conflicts.
    let conflicts = try Transfers.conflicts(in: plan)
    #expect(Set(conflicts.map(\.target.archivePath)) == ["read me.txt", "docs/b.txt", "docs/st*r[1]?.txt", "docs/-dash"])
    #expect(conflicts.allSatisfy { !$0.existing.isDirectory && $0.existing.url.isArchive })
    let policies: [String: ConflictPolicy] = ["read me.txt": .rename, "docs/b.txt": .overwrite,
                                              "docs/st*r[1]?.txt": .overwriteIfNewer, "docs/-dash": .skip]
    let choices = try #require(Transfers.resolve(conflicts) { conflict, _ in (policies[conflict.target.archivePath]!, false) })
    let before = try z.raw

    let errors = Transfers.transfer(.copy, plan: plan, policy: .skip, choices: choices)
    #expect(errors.isEmpty, "\(errors)")
    #expect(try z.read("read me.txt") == "content of read me.txt" && z.read("read me (2).txt") == "mine read me.txt")
    #expect(try z.read("docs/b.txt") == "mine docs/b.txt")
    #expect(try z.read("docs/st*r[1]?.txt") == "mine docs/st*r[1]?.txt") // newer than the packed one
    #expect(try z.read("docs/star1.txt") == "content of docs/star1.txt") // the name is no pattern
    #expect(try z.read("docs/-dash") == "content of docs/-dash" && z.stored("docs/-dash") == kept)
    #expect(try z.read("docs/new.txt") == "mine docs/new.txt")
    // Replaced, not added a second time.
    #expect(try z.raw.sorted() == (before + ["read me (2).txt", "docs/new.txt"]).sorted())

    // Without a decision nothing that exists is touched: skipped and said so.
    let undecided = Transfers.transfer(.copy, plan: plan, policy: .overwrite, choices: [:])
    #expect(undecided.count == 5 && undecided.allSatisfy { $0.message.contains("already exists") })
    // An older file does not replace a newer entry.
    let old = try z.s.file("old/docs/b.txt", "old")
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86400 * 3)], ofItemAtPath: old.path)
    #expect(try z.copy([old], to: z.top.child("docs"), policy: .overwriteIfNewer).isEmpty)
    #expect(try z.read("docs/b.txt") == "mine docs/b.txt")
    // An entry's date is known to the minute: a file from earlier or later in that minute is not newer
    // (it may be the older one), one from the next minute is.
    let same = try z.s.file("same/star1.txt", "same minute")
    for (seconds, replaces) in [(-15.0, false), (35, false), (45, true)] {
        try FileManager.default.setAttributes([.modificationDate: z.packed.addingTimeInterval(seconds)], ofItemAtPath: same.path)
        #expect(try z.copy([same], to: z.top.child("docs"), policy: .overwriteIfNewer).isEmpty)
        #expect(try z.read("docs/star1.txt") == (replaces ? "same minute" : "content of docs/star1.txt"), "\(seconds) s")
    }
    // A file does not replace a folder, nor a folder a file.
    let asFile = try z.s.file("clash/docs", "a file")
    let wrong = try z.copy([asFile], to: z.top, policy: .overwrite)
    #expect(wrong.count == 1 && wrong[0].message.contains("is a folder"))
    #expect(try z.read("docs/b.txt") == "mine docs/b.txt" && z.besideIt == ["a.zip"])
}

@Test func aMoveIntoAZipRemovesTheSourcesOnceTheArchiveIsComplete() throws {
    let z = try Zip()
    for name in ["one.txt", "tree/a.txt", "tree/sub/b.txt", "docs/b.txt", "docs/extra.txt"] { try z.s.file("src/" + name, "moved " + name) }
    let src = z.s.root.appendingPathComponent("src")
    let errors = try z.copy(["one.txt", "tree", "docs"].map(src.appendingPathComponent), to: z.top, .move, policy: .overwrite)
    #expect(errors.isEmpty, "\(errors)")
    #expect(try z.read("one.txt") == "moved one.txt" && z.read("tree/sub/b.txt") == "moved tree/sub/b.txt")
    #expect(try z.read("docs/b.txt") == "moved docs/b.txt" && z.read("docs/extra.txt") == "moved docs/extra.txt")
    #expect(try FileManager.default.contentsOfDirectory(atPath: src.path).isEmpty) // merged folders go too, once empty

    // A skipped file stays where it was, and so does its folder.
    try z.s.file("src/docs/b.txt", "again")
    try z.s.file("src/docs/third.txt", "third")
    #expect(try z.copy([src.appendingPathComponent("docs")], to: z.top, .move, policy: .skip).isEmpty)
    #expect(z.s.read("src/docs/b.txt") == "again" && !z.s.exists("src/docs/third.txt"))
    #expect(try z.read("docs/b.txt") == "moved docs/b.txt" && z.read("docs/third.txt") == "third")
}

@Test func aMoveThatCannotBeAddedKeepsItsSources() throws {
    let z = try Zip()
    let before = try Data(contentsOf: z.file)
    // zip reads names line by line, so a name with a line break stops the whole addition.
    try z.s.file("src/tree/ok.txt", "ok")
    try z.s.file("src/tree/line\nbreak.txt", "broken")
    try z.s.file("src/other.txt", "other")
    let src = z.s.root.appendingPathComponent("src")
    let errors = try z.copy([src.appendingPathComponent("tree"), src.appendingPathComponent("other.txt")], to: z.top, .move)
    #expect(errors.count == 1 && errors[0].message.contains("control character"), "\(errors)")
    #expect(z.s.read("src/tree/ok.txt") == "ok" && z.s.read("src/tree/line\nbreak.txt") == "broken")
    #expect(z.s.read("src/other.txt") == "other")
    #expect(try Data(contentsOf: z.file) == before && z.besideIt == ["a.zip"])

    // A target with such a name is refused by itself; the rest is added.
    let named = try z.copy([src.appendingPathComponent("other.txt")], to: z.top.child("a\tb.txt"))
    #expect(named.count == 1 && named[0].message.contains("not a name"))
    #expect(try Data(contentsOf: z.file) == before)
}

@Test func copiesFromOneZipIntoAnotherAndWithinOne() throws {
    let z = try Zip()
    let other = try Zip(["x.txt"])
    let progress = TransferProgress()
    // Unpacked next to the target archive, then added to it.
    let errors = try other.copy([z.top.child("docs"), z.top.child("read me.txt")], to: other.top.child("in"), progress: progress)
    #expect(errors.isEmpty, "\(errors)")
    #expect(try other.listed("in") == (Zip.names.filter { $0 != "other/keep (1).txt" }.map { "in/" + $0 }
        + ["in/docs", "in/docs/sub"]).sorted())
    #expect(try other.read("in/docs/sub/übung 1.pdf") == "content of docs/sub/übung 1.pdf")
    #expect(progress.snapshot.doneBytes == progress.snapshot.totalBytes && progress.snapshot.totalBytes > 0)
    #expect(try other.besideIt == ["a.zip"])

    // Within one archive, to another folder of it; onto itself keeps both, like a paste into the same folder.
    #expect(try z.copy([z.top.child("docs").child("b.txt")], to: z.top.child("other")).isEmpty)
    #expect(try z.copy([z.top.child("read me.txt")], to: z.top).isEmpty)
    #expect(try z.read("other/b.txt") == "content of docs/b.txt" && z.read("read me (2).txt") == "content of read me.txt")
    #expect(try z.read("read me.txt") == "content of read me.txt" && z.besideIt == ["a.zip"])
    // A folder is not copied into itself.
    let inside = try z.copy([z.top.child("docs")], to: z.top.child("docs").child("sub"))
    #expect(inside.count == 1 && inside[0].message.contains("into itself"))
}

@Test func aFolderIsNotAddedToAnArchiveInsideIt() throws {
    let z = try Zip()
    let before = try Data(contentsOf: z.file)
    let errors = try z.copy([z.file.deletingLastPathComponent()], to: z.top)
    #expect(errors.count == 1 && errors[0].message.contains("into itself"))
    #expect(try Data(contentsOf: z.file) == before && z.besideIt == ["a.zip"])
}

@Test func anArchiveThatChangedMeanwhileIsLeftAsItIsNow() throws {
    let z = try Zip(["a.txt"])
    let staging = try Archive.Staging(for: z.file)
    defer { staging.remove() }
    try "mine".write(to: try staging.place(for: z.top.child("mine.txt")), atomically: true, encoding: .utf8)
    // Something else writes the archive while the files for it are collected.
    try z.s.file("packed/theirs.txt", "theirs")
    try tool("zip", ["-q", z.file.path, "theirs.txt"], in: z.s.root.appendingPathComponent("packed"))
    let theirs = try Data(contentsOf: z.file)

    #expect { try Archive.add(staging, progress: TransferProgress()) } throws: { "\($0)".contains("changed meanwhile") }
    #expect(try Data(contentsOf: z.file) == theirs)

    // Another file of the same size and date in its place is another archive too.
    let again = try Archive.Staging(for: z.file)
    defer { again.remove() }
    try "mine".write(to: try again.place(for: z.top.child("mine.txt")), atomically: true, encoding: .utf8)
    let fm = FileManager.default
    let swapped = z.s.root.appendingPathComponent("swapped.zip")
    try theirs.write(to: swapped)
    try fm.setAttributes([.modificationDate: try #require(try fm.attributesOfItem(atPath: z.file.path)[.modificationDate])],
                         ofItemAtPath: swapped.path)
    #expect(rename(swapped.path, z.file.path) == 0)
    #expect { try Archive.add(again, progress: TransferProgress()) } throws: { "\($0)".contains("changed meanwhile") }
    #expect(try Data(contentsOf: z.file) == theirs && z.listed() == ["a.txt", "theirs.txt"])
}

@Test func aLinkToAZipStaysALinkAndItsFileIsChanged() throws {
    let z = try Zip()
    let link = try z.s.dir("links").appendingPathComponent("linked.zip")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: z.file)
    let top = URL.archive(link)
    #expect(try Archive.list(top, showHidden: true).map(\.name) == ["..", "docs", "other", "read me.txt"])
    let file = try z.s.file("src/new.txt", "new")

    #expect(try z.copy([file], to: top.child("docs")).isEmpty)
    #expect(Archive.makeDirectory(top.child("made")).isEmpty)
    #expect(Transfers.delete([top.child("read me.txt")]).isEmpty)
    // Listed anew through the link, and it is the file behind it that changed.
    #expect(try Archive.list(top, showHidden: true).map(\.name) == ["..", "docs", "made", "other"])
    #expect(try z.read("docs/new.txt") == "new" && z.listed().contains("made") && !z.listed().contains("read me.txt"))
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == z.file.path)
    // Collected next to the file, not next to the link; nothing is left in either place.
    #expect(try z.besideIt == ["a.zip"])
    #expect(try FileManager.default.contentsOfDirectory(atPath: link.deletingLastPathComponent().path) == ["linked.zip"])
}

@Test func aZipProtectedAgainstWritingIsNotChanged() throws {
    let z = try Zip()
    let fm = FileManager.default
    try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: z.file.path)
    let before = try Data(contentsOf: z.file)
    let file = try z.s.file("src/new.txt", "new")
    for name in ["a.txt", "sub/b.txt", "sub/c.txt"] { try z.s.file("src/docs/" + name, "more") }
    let folder = z.s.root.appendingPathComponent("src/docs") // merges with the one in the archive, file by file
    // Said once for the archive, however many files were to go into it.
    for errors in [try z.copy([file, folder], to: z.top, .move), try z.copy([file, folder], to: z.top.child("fresh")),
                   Archive.makeDirectory(z.top.child("made")),
                   Transfers.delete([z.top.child("read me.txt"), z.top.child("docs")])] {
        #expect(errors.count == 1 && errors[0].message.contains("protected against writing"), "\(errors)")
        #expect(errors.first?.source.lastPathComponent == "a.zip")
    }
    #expect(try Data(contentsOf: z.file) == before && z.besideIt == ["a.zip"] && z.s.read("src/new.txt") == "new")
    #expect(z.s.read("src/docs/sub/c.txt") == "more")
    // An archive that is gone is said to be gone, not to be protected.
    let gone = try z.copy([file, folder], to: .archive(z.s.root.appendingPathComponent("folder/gone.zip")))
    #expect(gone.count == 1 && !gone[0].message.contains("protected"), "\(gone)")
    #expect(try fm.attributesOfItem(atPath: z.file.path)[.posixPermissions] as? Int == 0o444)

    // Writable again, it is changed, and the new file has the permissions the old one had.
    try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: z.file.path)
    #expect(try z.copy([file], to: z.top).isEmpty)
    #expect(try z.read("new.txt") == "new")
    #expect(try fm.attributesOfItem(atPath: z.file.path)[.posixPermissions] as? Int == 0o640)
}

@Test func namesTheCollectingFolderTakesForOneAreFound() {
    func collision(_ paths: String..., ignoringCase: Bool = true) -> [String]? {
        Archive.Staging.collision(in: paths, ignoringCase: ignoringCase).map { [$0.0, $0.1] }
    }
    #expect(collision("/s/add/docs/README.md", "/s/add/docs/a.txt", "/s/add/docs/Readme.md")
        == ["/s/add/docs/README.md", "/s/add/docs/Readme.md"])
    #expect(collision("/s/add/Docs", "/s/add/docs/a.txt", "/s/add/DOCS") == ["/s/add/Docs", "/s/add/DOCS"])
    #expect(collision("/s/add/\u{E9}.txt", "/s/add/e\u{301}.txt") != nil) // é as one character and as two
    #expect(collision("/s/add/a/README.md", "/s/add/b/readme.md", "/s/add/readme.md") == nil)
    #expect(collision() == nil)
    // A disk that tells upper and lower case apart keeps such names apart, but not the two ways to store é.
    #expect(collision("/s/add/README.md", "/s/add/Readme.md", ignoringCase: false) == nil)
    #expect(collision("/s/add/\u{E9}.txt", "/s/add/e\u{301}.txt", ignoringCase: false) != nil)
}

/// On a disk that tells upper and lower case apart, as a remote machine's usually does. Opt-in:
/// `TC_CASE_SENSITIVE_TEST=1 swift test --filter namesThatDifferOnlyInCase`. It creates a 64 MB disk image
/// in its sandbox, mounts it there (not under /Volumes, not shown in Finder) and detaches it afterwards.
@Test(.enabled(if: ProcessInfo.processInfo.environment["TC_CASE_SENSITIVE_TEST"] != nil))
func namesThatDifferOnlyInCaseAreNotMergedOnTheirWayIntoAZip() throws {
    let z = try Zip(["a.txt"])
    let image = z.s.root.appendingPathComponent("case-sensitive.dmg"), volume = try z.s.dir("volume")
    try tool("hdiutil", ["create", "-quiet", "-size", "64m", "-fs", "Case-sensitive APFS", "-volname", "tc-case", image.path])
    try tool("hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", volume.path, image.path])
    defer { _ = try? tool("hdiutil", ["detach", "-quiet", "-force", volume.path]) }
    try z.s.file("volume/far/tree/README.md", "upper")
    try z.s.file("volume/far/tree/Readme.md", "lower")
    try z.s.file("volume/far/tree/other.txt", "other")
    try z.s.file("volume/far/single.txt", "single")
    let far = volume.appendingPathComponent("far"), tree = far.appendingPathComponent("tree")
    #expect(try FileManager.default.contentsOfDirectory(atPath: tree.path).count == 3)

    // Next to the archive the two would be one file: the folder is refused, and the move keeps all of it.
    let progress = TransferProgress()
    let errors = try z.copy([tree, far.appendingPathComponent("single.txt")], to: z.top, .move, progress: progress)
    #expect(errors.count == 1 && errors[0].source.lastPathComponent == "tree" && errors[0].message.contains("one name"), "\(errors)")
    #expect(z.s.read("volume/far/tree/README.md") == "upper" && z.s.read("volume/far/tree/Readme.md") == "lower")
    #expect(z.s.read("volume/far/tree/other.txt") == "other" && !z.s.exists("volume/far/single.txt"))
    #expect(try z.listed() == ["a.txt", "single.txt"] && z.besideIt == ["a.zip"])
    #expect(progress.snapshot.doneBytes == progress.snapshot.totalBytes)

    // One at a time they both arrive: the archive tells them apart.
    for name in ["README.md", "Readme.md"] {
        #expect(try z.copy([tree.appendingPathComponent(name)], to: z.top.child("tree").child(name)).isEmpty, "\(name)")
    }
    #expect(try z.listed("tree") == ["tree/README.md", "tree/Readme.md"])
    #expect(try z.read("tree/README.md") == "upper" && z.read("tree/Readme.md") == "lower")

    // An archive on that disk collects its files there, where the two names are two: nothing is refused.
    let there = volume.appendingPathComponent("there.zip")
    try FileManager.default.copyItem(at: z.file, to: there)
    #expect(try z.copy([tree], to: URL.archive(there).child("in"), .move).isEmpty)
    #expect(try Archive.listTree(URL.archive(there).child("in")).map(\.url.archivePath).sorted()
        == ["in/README.md", "in/Readme.md", "in/other.txt"])
    #expect(!z.s.exists("volume/far/tree"))
}

@Test func deletingAFolderLeavesNamesThatOnlyBeginLikeIt() throws {
    let z = try Zip(["docs/a.txt", "docs2/b.txt", "docs.txt", "docs /c.txt", "do/cs.txt"])
    #expect(Transfers.delete([z.top.child("docs")]).isEmpty)
    #expect(try z.listed() == ["do", "do/cs.txt", "docs ", "docs /c.txt", "docs.txt", "docs2", "docs2/b.txt"])
    #expect(try z.read("docs2/b.txt") == "content of docs2/b.txt")
}

// MARK: - New folders

@Test func makesFoldersInAZip() throws {
    let z = try Zip()
    let kept = try z.stored("docs/b.txt")
    #expect(Archive.makeDirectory(z.top.child("docs").child("new")).isEmpty)
    #expect(Archive.makeDirectory(z.top.child("a").child("b").child("c")).isEmpty)
    #expect(try z.raw.contains("docs/new/") && z.raw.contains("a/b/c/"))
    let folders = try Archive.list(z.top, showHidden: true).filter(\.isDirectory).map(\.name)
    #expect(folders == ["..", "a", "docs", "other"])
    #expect(try Archive.list(z.top.child("docs").child("new"), showHidden: true).map(\.name) == [".."])

    // Not over what is there, not below a file, and not by a name that leads out or cannot be listed.
    for (target, reason) in [(z.top.child("docs"), "already exists"), (z.top.child("read me.txt"), "already exists"),
                             (z.top.child("read me.txt").child("below"), "is a file"),
                             (URL.archive(z.file, path: "../out"), "not a name"),
                             (URL.archive(z.file, path: "docs/../../out"), "not a name"),
                             (URL.archive(z.file, path: "line\nbreak"), "not a name"), (z.top, "not a name")] {
        let errors = Archive.makeDirectory(target)
        #expect(errors.count == 1 && errors[0].message.contains(reason), "\(target): \(errors)")
    }
    #expect(!z.s.exists("out") && !z.s.exists("folder/out"))
    #expect(try z.stored("docs/b.txt") == kept && z.besideIt == ["a.zip"])
}

// MARK: - Deleting

@Test(arguments: [[], ["-D"]])
func deletesEntriesAndWholeFoldersFromAZip(flags: [String]) throws {
    let z = try Zip(flags: flags) // with and without entries for the folders themselves
    let kept = try ["docs/star1.txt", "other/keep (1).txt"].map(z.stored)
    let docs = z.top.child("docs")
    // A name with pattern characters deletes that entry alone.
    #expect(Transfers.delete([docs.child("st*r[1]?.txt"), docs.child("-dash"), z.top.child("read me.txt")]).isEmpty)
    #expect(try z.listed() == ["docs", "docs/@at", #"docs/back\slash"#, "docs/b.txt", "docs/star1.txt", "docs/sub",
                               "docs/sub/übung 1.pdf", "other", "other/keep (1).txt"].sorted())
    #expect(try ["docs/star1.txt", "other/keep (1).txt"].map(z.stored) == kept)

    // A folder goes with everything in it; what is no longer there is said, and the rest is deleted.
    let errors = Transfers.delete([docs.child("sub"), docs.child("gone.txt"), docs.child("@at")])
    #expect(errors.count == 1 && errors[0].message.contains("no longer"))
    #expect(try z.listed("docs") == [#"docs/back\slash"#, "docs/b.txt", "docs/star1.txt"].sorted())
    #expect(Transfers.delete([docs]).isEmpty)
    #expect(try z.listed() == ["other", "other/keep (1).txt"] && z.stored("other/keep (1).txt") == kept[1])
    #expect(try z.raw.allSatisfy { $0.hasPrefix("other/") })
    #expect(try z.besideIt == ["a.zip"])
    // The files the archive was packed from are files on disk: nothing of them is touched.
    #expect(z.s.read("packed/docs/b.txt") == "content of docs/b.txt")
}

@Test func otherArchivesStayReadOnly() throws {
    let z = try Zip()
    let tar = z.s.root.appendingPathComponent("folder/b.tar.gz")
    try tool("tar", ["-czf", tar.path, "-C", z.s.root.appendingPathComponent("packed").path, "."])
    let before = try Data(contentsOf: tar)
    let top = URL.archive(tar)
    let file = try z.s.file("new.txt", "new")

    for errors in [try z.copy([file], to: top), try z.copy([file], to: top.child("docs"), .move),
                   Transfers.delete([top.child("read me.txt")]), Archive.makeDirectory(top.child("new"))] {
        #expect(errors.count == 1 && errors[0].message.contains("only zip archives can be changed"), "\(errors)")
    }
    // Out of any archive files are copied, not moved.
    for archive in [top, z.top] {
        let out = Transfers.transfer(.move, plan: [(archive.child("read me.txt"), z.s.root.appendingPathComponent("moved.txt"))],
                                     policy: .overwrite)
        #expect(out.count == 1 && out[0].message.contains("not moved"))
    }
    #expect(try Data(contentsOf: tar) == before && z.s.read("new.txt") == "new" && !z.s.exists("moved.txt"))
    #expect(try z.besideIt.sorted() == ["a.zip", "b.tar.gz"])
    // Neither kind is compared or synchronized with a folder.
    #expect(!DirectoryCompare.canCompare(z.top, z.s.root) && !DirectoryCompare.canCompare(z.s.root, top))
}

// MARK: - Archives made to deceive

/// A zip written by hand, entry by entry: names the system tools would not store.
private func handmadeZip(_ entries: [(name: String, data: String)], at file: URL) throws {
    func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1))) }
        }
        return ~crc
    }
    var out = Data(), directory = Data()
    func put(_ value: UInt32, _ bytes: Int, into data: inout Data) {
        for shift in 0..<bytes { data.append(UInt8((value >> (8 * UInt32(shift))) & 0xFF)) }
    }
    for entry in entries {
        let name = Array(entry.name.utf8), data = Array(entry.data.utf8)
        let isFolder = entry.name.hasSuffix("/")
        // Version, flags (UTF-8 names), stored, 10:00 on 15 January 2026, checksum, sizes, name length.
        var fields = Data()
        for (value, bytes) in [(20, 2), (0x0800, 2), (0, 2), (10 << 11, 2), ((46 << 9) | (1 << 5) | 15, 2),
                               (crc32(data), 4), (UInt32(data.count), 4), (UInt32(data.count), 4),
                               (UInt32(name.count), 2), (0, 2)] as [(UInt32, Int)] {
            put(value, bytes, into: &fields)
        }
        let offset = UInt32(out.count)
        put(0x0403_4B50, 4, into: &out)
        out.append(fields)
        out.append(contentsOf: name + data)
        put(0x0201_4B50, 4, into: &directory)
        put(0x031E, 2, into: &directory) // made on Unix
        directory.append(fields)
        for (value, bytes) in [(0, 2), (0, 2), (0, 2), ((isFolder ? 0o040755 : 0o100644) << 16, 4), (offset, 4)] as [(UInt32, Int)] {
            put(value, bytes, into: &directory)
        }
        directory.append(contentsOf: name)
    }
    let start = UInt32(out.count)
    out.append(directory)
    for (value, bytes) in [(0x0605_4B50, 4), (0, 2), (0, 2), (UInt32(entries.count), 2), (UInt32(entries.count), 2),
                           (UInt32(directory.count), 4), (start, 4), (0, 2)] as [(UInt32, Int)] {
        put(value, bytes, into: &out)
    }
    try out.write(to: file)
}

/// `folder/hostile.zip` in a sandbox, with names that lead out of an archive or imitate other entries,
/// and files where an unpacking of those names would end up.
private struct Hostile {
    let s = try! Sandbox()
    let file: URL
    var top: URL { .archive(file) }
    static let names = ["ok.txt", "../escaped.txt", "../../escaped.txt", "/absolute.txt", "docs/../../escaped.txt",
                        "./dot/a.txt", "dot/b.txt", "twice.txt", "twice.txt", "docs/line\nbreak.txt", "docs/a*.txt",
                        "docs/ab.txt", "docs/"]

    init() throws {
        file = try s.dir("folder").appendingPathComponent("hostile.zip")
        try handmadeZip(Self.names.map { ($0, $0.hasSuffix("/") ? "" : "inside " + $0) }, at: file)
        try s.file("escaped.txt", "outside")
        try s.file("folder/escaped.txt", "outside")
        try s.file("folder/absolute.txt", "outside")
    }

    var raw: [String] {
        get throws { try tool("unzip", ["-Z1", file.path]).split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }
    }

    func read(_ path: String) throws -> String {
        let out = s.root.appendingPathComponent("read-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: out) }
        try Archive.extract(.archive(file, path: path), to: out)
        return try String(contentsOf: out, encoding: .utf8)
    }

    /// Nothing outside the archive was written, replaced or removed.
    func expectUntouchedOutside() throws {
        #expect(s.read("escaped.txt") == "outside" && s.read("folder/escaped.txt") == "outside")
        #expect(s.read("folder/absolute.txt") == "outside")
        #expect(try FileManager.default.contentsOfDirectory(atPath: s.root.path).sorted()
            .filter { !$0.hasPrefix("read-") && $0 != "src" } == ["escaped.txt", "folder"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: s.root.appendingPathComponent("folder").path).sorted()
            == ["absolute.txt", "escaped.txt", "hostile.zip"])
    }
}

@Test func addingToAHostileZipTouchesNothingOutsideIt() throws {
    let h = try Hostile()
    // Listed: what has a plain path. Names that lead out, and one with a line break, are not.
    #expect(try Archive.listTree(h.top).map(\.url.archivePath).sorted()
        == ["absolute.txt", "docs", "docs/a*.txt", "docs/ab.txt", "dot", "dot/a.txt", "dot/b.txt", "ok.txt", "twice.txt"])
    for name in ["new.txt", "dot/a.txt", "twice.txt", "absolute.txt", "escaped.txt"] { try h.s.file("src/" + name, "mine " + name) }
    let src = h.s.root.appendingPathComponent("src")
    let sources = ["new.txt", "dot", "twice.txt", "absolute.txt", "escaped.txt"].map(src.appendingPathComponent)

    let errors = Transfers.transfer(.copy, plan: try Transfers.plan(sources: sources, destination: h.top), policy: .overwrite)
    // zip finds no entry stored as "./dot/a.txt" or "/absolute.txt": those are not replaced, and no second one is added.
    #expect(Set(errors.map(\.source.lastPathComponent)) == ["a.txt", "absolute.txt"] && errors.count == 2, "\(errors)")
    #expect(errors.allSatisfy { $0.message.contains("cannot be replaced") })
    #expect(try h.read("dot/a.txt") == "inside ./dot/a.txt" && h.read("absolute.txt") == "inside /absolute.txt")
    #expect(try h.raw.contains("./dot/a.txt") && h.raw.contains("/absolute.txt"))
    #expect(try !h.raw.contains("dot/a.txt") && !h.raw.contains("absolute.txt"))
    // The others are replaced or added, and held once afterwards, also the one the archive had twice.
    for name in ["new.txt", "twice.txt", "escaped.txt"] {
        #expect(try h.read(name) == "mine " + name, "\(name)")
        #expect(try h.raw.filter { $0 == name }.count == 1, "\(name)")
        #expect(try Archive.index(of: h.file)[name]?.isRepeated == false, "\(name)")
    }
    #expect(try h.read("dot/b.txt") == "inside dot/b.txt" && h.read("ok.txt") == "inside ok.txt")
    // What is not listed is not touched: it is still in the archive, as it was.
    for name in ["../escaped.txt", "../../escaped.txt", "docs/../../escaped.txt"] { #expect(try h.raw.contains(name), "\(name)") }
    try h.expectUntouchedOutside()
}

@Test func deletingFromAHostileZipTouchesNothingOutsideIt() throws {
    let h = try Hostile()
    // Both of the repeated one go, and the one that reads like a pattern, which is none. zip finds no
    // entry stored as "/absolute.txt" or "./dot/a.txt": those stay, and it is said.
    let doomed = ["absolute.txt", "dot/a.txt", "twice.txt", "docs/a*.txt"].map { URL.archive(h.file, path: $0) }
    let unreachable = Transfers.delete(doomed)
    #expect(Set(unreachable.map(\.source.archivePath)) == ["absolute.txt", "dot/a.txt"] && unreachable.count == 2)
    #expect(unreachable.allSatisfy { $0.message.contains("cannot be deleted") }, "\(unreachable)")
    #expect(try Archive.listTree(h.top).map(\.url.archivePath).sorted()
        == ["absolute.txt", "docs", "docs/ab.txt", "dot", "dot/a.txt", "dot/b.txt", "ok.txt"])
    #expect(try !h.raw.contains("twice.txt") && h.raw.contains("../escaped.txt"))
    try h.expectUntouchedOutside()

    // Places that are not listed cannot be named for a delete: nothing happens, in the archive or outside.
    let before = try Data(contentsOf: h.file)
    for path in ["../escaped.txt", "../../escaped.txt", "docs/../../escaped.txt", "docs/line\nbreak.txt", ""] {
        let errors = Transfers.delete([URL.archive(h.file, path: path)])
        #expect(errors.allSatisfy { $0.message.contains("no longer") }, "\(path): \(errors)")
    }
    #expect(try Data(contentsOf: h.file) == before)
    // A whole folder goes with what is listed in it; the entry that leads out through it stays.
    #expect(Transfers.delete([h.top.child("docs")]).isEmpty)
    #expect(try h.raw.contains("docs/../../escaped.txt") && !h.raw.contains("docs/ab.txt"))
    try h.expectUntouchedOutside()

    // A folder that is only there through an entry zip does not find: said for the entry, and zip is
    // not run for a folder that has no entry of its own.
    let implied = Transfers.delete([h.top.child("dot")])
    #expect(implied.map(\.source.archivePath) == ["dot/a.txt"] && implied[0].message.contains("cannot be deleted"), "\(implied)")
    #expect(try h.raw.contains("dot/b.txt") == false && h.raw.contains("./dot/a.txt"))
    let kept = try Data(contentsOf: h.file)
    let only = Transfers.delete([h.top.child("dot")])
    #expect(only.map(\.source.archivePath) == ["dot/a.txt"] && only[0].message.contains("cannot be deleted"), "\(only)")
    #expect(try Data(contentsOf: h.file) == kept)
    try h.expectUntouchedOutside()
}

@Test func nothingIsAddedUnderANameThatLeadsOut() throws {
    let h = try Hostile()
    let before = try Data(contentsOf: h.file)
    let file = try h.s.file("src/mine.txt", "mine")
    for path in ["../escaped.txt", "../../escaped.txt", "docs/../../escaped.txt", "docs/./x", "a\u{7}b", "docs/tab\there"] {
        let errors = Transfers.transfer(.copy, plan: [(file, URL.archive(h.file, path: path))], policy: .overwrite)
        #expect(errors.count == 1 && errors[0].message.contains("not a name"), "\(path): \(errors)")
    }
    // Through a link that was just added, a second file would leave the folder they are collected in.
    let outside = try h.s.dir("src/outside")
    let link = h.s.root.appendingPathComponent("src/Link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
    let errors = Transfers.transfer(.copy, plan: [(link, h.top.child("via")), (file, h.top.child("via").child("mine.txt")),
                                                  (file, h.top.child("VIA").child("mine.txt"))], policy: .overwrite)
    #expect(errors.count == 2 && errors.allSatisfy { $0.message.contains("is a link") }, "\(errors)")
    #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    #expect(try Archive.index(of: h.file)["via"]?.isSymlink == true) // the link itself was added
    #expect(try Data(contentsOf: h.file) != before)
    #expect(try FileManager.default.contentsOfDirectory(atPath: h.s.root.appendingPathComponent("src").path).sorted()
        == ["Link", "mine.txt", "outside"])

    // Two sources for one place (search results can hold a link and a folder of one name): the second
    // would be written through the first. It is refused, and a move keeps it.
    try h.s.file("b/docs2/inner.txt", "inner")
    let folder = h.s.root.appendingPathComponent("b/docs2")
    let twice = Transfers.transfer(.move, plan: [(link, h.top.child("docs2")), (folder, h.top.child("docs2")),
                                                 (file, h.top.child("DOCS2"))], policy: .overwrite)
    #expect(twice.count == 2 && twice.allSatisfy { $0.message.contains("is being added") }, "\(twice)")
    #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    #expect(h.s.read("b/docs2/inner.txt") == "inner" && h.s.read("src/mine.txt") == "mine")
    #expect(try Archive.index(of: h.file)["docs2"]?.isSymlink == true)
    #expect(!FileManager.default.fileExists(atPath: link.path) && (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == nil)
}

// MARK: - In the queue: remote sources, Pause and Cancel

@Suite(.serialized) final class ArchiveWriteTransferTests {
    private static let size = 192 * 1_048_576

    init() {
        SFTP.loopbackUsers.withLock { $0 += 1 }
    }

    deinit {
        SFTP.loopbackUsers.withLock { $0 -= 1 }
    }

    /// Files on another machine are downloaded next to the archive and added from there.
    @Test func addsFilesFromARemoteMachine() throws {
        let z = try Zip()
        for name in ["one.txt", "tree/it's a 'quoted' name.txt", "tree/sub/übung 2.pdf"] { try z.s.file("far/" + name, "far " + name) }
        let remote = URL.remote(host: SFTP.loopbackHost, path: z.s.root.appendingPathComponent("far").path)
        let progress = TransferProgress()
        let errors = try z.copy([remote.child("one.txt"), remote.child("tree")], to: z.top.child("docs"), progress: progress)
        #expect(errors.isEmpty, "\(errors)")
        #expect(try z.read("docs/one.txt") == "far one.txt")
        #expect(try z.read("docs/tree/it's a 'quoted' name.txt") == "far tree/it's a 'quoted' name.txt")
        #expect(try z.read("docs/tree/sub/übung 2.pdf") == "far tree/sub/übung 2.pdf")
        #expect(progress.snapshot.doneBytes == progress.snapshot.totalBytes && progress.snapshot.totalBytes > 0)
        #expect(try z.besideIt == ["a.zip"])

        // Moved: gone on the other machine once they are in the archive.
        #expect(try z.copy([remote.child("tree")], to: z.top, .move).isEmpty)
        #expect(try z.read("tree/sub/übung 2.pdf") == "far tree/sub/übung 2.pdf")
        #expect(!z.s.exists("far/tree") && z.s.exists("far/one.txt"))
    }

    /// A file of random bytes, which takes zip a moment to pack.
    private func bigFile(in s: Sandbox) throws -> URL {
        let big = try s.dir("src").appendingPathComponent("big ünïcode.bin")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let out = try FileHandle(forWritingTo: big)
        var block = Data((0..<1_048_576).map { _ in UInt8.random(in: 0...255) })
        for index in 0..<Self.size / 1_048_576 {
            block[0] = UInt8(index)
            try out.write(contentsOf: block)
        }
        try out.close()
        return big
    }

    /// Bytes of the changed archive zip has written so far, in the hidden folder next to the archive.
    private func written(beside archive: URL) -> Int64 {
        let fm = FileManager.default
        let folder = archive.deletingLastPathComponent()
        guard let staging = (try? fm.contentsOfDirectory(atPath: folder.path))?.first(where: { $0.hasPrefix(".tc-archive-") }),
              let files = try? fm.contentsOfDirectory(at: folder.appendingPathComponent(staging),
                                                      includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        else { return 0 }
        return files.reduce(0) { sum, file in
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            return sum + (values?.isRegularFile == true ? Int64(values?.fileSize ?? 0) : 0)
        }
    }

    private func waitForMidFile(beside archive: URL) {
        let deadline = Date().addingTimeInterval(30)
        while written(beside: archive) < 4_000_000, Date() < deadline { usleep(500) }
    }

    @Test func addingToAZipPausesAndCancelsMidFile() throws {
        let z = try Zip()
        let big = try bigFile(in: z.s)
        let small = try z.s.file("src/small.txt", "small")
        let original = try Data(contentsOf: z.file)
        func start(_ kind: TransferKind, _ progress: TransferProgress) throws -> DispatchSemaphore {
            let plan = try Transfers.plan(sources: [small, big], destination: z.top.child("docs"))
            let finished = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                #expect(Transfers.transfer(kind, plan: plan, policy: .skip, progress: progress).isEmpty)
                finished.signal()
            }
            return finished
        }

        // Cancelled while zip packs the big file: the archive is the one it was, and nothing is left beside it.
        var progress = TransferProgress()
        var finished = try start(.move, progress)
        waitForMidFile(beside: z.file)
        #expect(written(beside: z.file) < Int64(Self.size))
        progress.cancel()
        #expect(finished.wait(timeout: .now() + 60) == .success)
        #expect(try Data(contentsOf: z.file) == original && z.besideIt == ["a.zip"])
        #expect(z.s.read("src/small.txt") == "small" && FileManager.default.fileExists(atPath: big.path)) // a move, not done
        #expect(progress.snapshot.doneBytes < progress.snapshot.totalBytes)

        // Cancelled while paused.
        progress = TransferProgress()
        finished = try start(.copy, progress)
        waitForMidFile(beside: z.file)
        progress.pause()
        Thread.sleep(forTimeInterval: 0.3)
        progress.cancel()
        #expect(finished.wait(timeout: .now() + 60) == .success)
        #expect(try Data(contentsOf: z.file) == original && z.besideIt == ["a.zip"])

        // Paused: zip stands still and the archive stays the old one; resumed, it is replaced by the complete new one.
        progress = TransferProgress()
        finished = try start(.copy, progress)
        waitForMidFile(beside: z.file)
        progress.pause()
        Thread.sleep(forTimeInterval: 0.3)
        let arrived = written(beside: z.file)
        #expect(arrived >= 4_000_000 && arrived < Int64(Self.size), "paused at \(arrived) bytes")
        Thread.sleep(forTimeInterval: 0.5)
        #expect(written(beside: z.file) == arrived)
        #expect(finished.wait(timeout: .now()) == .timedOut)
        #expect(try Data(contentsOf: z.file) == original)
        progress.resume()
        #expect(finished.wait(timeout: .now() + 120) == .success)
        #expect(try z.read("docs/small.txt") == "small" && z.read("read me.txt") == "content of read me.txt")
        #expect(try Archive.index(of: z.file)["docs/" + big.lastPathComponent]?.size == Int64(Self.size))
        #expect(progress.snapshot.doneBytes == progress.snapshot.totalBytes)
        #expect(progress.snapshot.totalBytes == 2 * Int64(Self.size + 5))
        #expect(try z.besideIt == ["a.zip"])

        // A delete in a big archive is cancelled the same way, or before it began.
        progress = TransferProgress()
        progress.cancel()
        #expect(Transfers.delete([z.top.child("read me.txt")], progress: progress).isEmpty)
        #expect(try z.read("read me.txt") == "content of read me.txt" && z.besideIt == ["a.zip"])
    }
}
