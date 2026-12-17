import Foundation
import Testing
@testable import TotalishCore

// Archives the system tools would not write: made to deceive, or just unusual.

/// A member of a tar file written by hand.
private struct Member {
    var name: [UInt8]
    var data = ""
    /// "0" file, "1" hard link, "2" symlink, "3" character device, "4" block device, "5" folder, "6" pipe.
    var type: Character = "0"
    var link = ""
    var owner = "mira"
    var modified = Date().addingTimeInterval(-3600)

    init(_ name: String, _ data: String = "", type: Character = "0", link: String = "", owner: String = "mira",
         modified: Date = Date().addingTimeInterval(-3600)) {
        self.init(bytes: Array(name.utf8), data, type: type, link: link, owner: owner, modified: modified)
    }

    init(bytes: [UInt8], _ data: String = "", type: Character = "0", link: String = "", owner: String = "mira",
         modified: Date = Date().addingTimeInterval(-3600)) {
        (name, self.data, self.type, self.link, self.owner, self.modified) = (bytes, data, type, link, owner, modified)
    }
}

/// Writes `members` as a tar file (ustar headers) into a new sandbox and returns its top level.
private func tarball(_ members: [Member], in s: Sandbox, name: String = "hostile.tar") throws -> URL {
    var out = Data()
    for member in members {
        var header = [UInt8](repeating: 0, count: 512)
        func put(_ bytes: some Sequence<UInt8>, at offset: Int) {
            let bytes = Array(bytes)
            header.replaceSubrange(offset..<offset + bytes.count, with: bytes)
        }
        func octal(_ value: Int, digits: Int) -> String.UTF8View { String(format: "%0\(digits)o", value).utf8 }
        let size = member.type == "0" ? member.data.utf8.count : 0
        put(member.name, at: 0)
        put(octal(member.type == "5" ? 0o755 : 0o644, digits: 7), at: 100)
        put(octal(501, digits: 7), at: 108)
        put(octal(20, digits: 7), at: 116)
        put(octal(size, digits: 11), at: 124)
        put(octal(Int(member.modified.timeIntervalSince1970), digits: 11), at: 136)
        put(String(member.type).utf8, at: 156)
        put(member.link.utf8, at: 157)
        put("ustar".utf8, at: 257)
        put("00".utf8, at: 263)
        put(member.owner.utf8, at: 265)
        put("staff".utf8, at: 297)
        put("        ".utf8, at: 148) // the checksum counts its own field as spaces
        put(octal(header.reduce(0) { $0 + Int($1) }, digits: 6), at: 148)
        header[154] = 0
        out.append(contentsOf: header)
        if size > 0 {
            out.append(Data(member.data.utf8))
            out.append(Data(count: (512 - size % 512) % 512))
        }
    }
    out.append(Data(count: 1024))
    let file = s.root.appendingPathComponent(name)
    try out.write(to: file)
    return .archive(file)
}

/// F5 with everything in `folder` marked (or only `names`), into the new folder `out` of the sandbox.
private func copyOut(of folder: URL, only names: [String]? = nil, to out: String, in s: Sandbox) throws -> [TransferError] {
    let items = try Archive.list(folder, showHidden: true).filter { !$0.isParentLink && names?.contains($0.name) != false }
    #expect(names == nil || items.count == names!.count)
    return Transfers.transfer(.copy, plan: try Transfers.plan(sources: items.map(\.url), destination: try s.dir(out)),
                              policy: .skip)
}

@Test func ownerNamesInAnArchiveCannotFakeOrHideEntries() throws {
    let s = try Sandbox()
    // Where tar prints owners by name, this one reads as the size, date and name of a file "FAKE …".
    let top = try tarball([Member("real.txt", "real"),
                           Member("shadowed.txt", "s", owner: "u 5 Jan  1 10:00 FAKE")], in: s)
    #expect(try Archive.list(top, showHidden: true).map(\.name) == ["..", "real.txt", "shadowed.txt"])
    #expect(try copyOut(of: top, to: "out", in: s).isEmpty)
    #expect(s.read("out/shadowed.txt") == "s")
}

@Test func anArchiveListsOnlyFilesFoldersAndLinksWithPlainNames() throws {
    let s = try Sandbox()
    let top = try tarball([
        Member("plain.txt", "p"),
        Member("pipe", type: "6"), Member("character device", type: "3"), Member("block device", type: "4"),
        Member("folder/", type: "5"), Member("folder/in.txt", "in"),
        Member("link", type: "2", link: "plain.txt"), Member("twin", type: "1", link: "plain.txt"),
        Member("line\nbreak.txt", "x"), Member("return\rhere", "x"), Member("tab\there", "x"),
        Member("esc\u{1B}[31mred", "x"), Member("bell\u{7}/inside.txt", "x"),
    ], in: s)
    #expect(try Archive.list(top, showHidden: true).map(\.name) == ["..", "folder", "link", "plain.txt", "twin"])
    #expect(try copyOut(of: top, to: "out", in: s).isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: s.root.appendingPathComponent("out").path).sorted()
        == ["folder", "link", "plain.txt", "twin"])
}

@Test func copiesOutWhatTarFindsHardToUnpack() throws {
    let s = try Sandbox()
    let outside = try s.dir("outside")
    let top = try tarball([
        Member("t.txt", "target content"),
        Member("h.txt", type: "1", link: "t.txt"),
        Member("sub/deep link.txt", type: "1", link: "t.txt"),
        Member("x", "first"), Member("x", "second, longer"),
        Member("e\u{301}.txt", "two characters"), Member("\u{E9}.txt", "one character"),
        Member("file", "plain file"), Member("file$", "dollar file"), Member("a$b", "dollar inside"), Member("$", "only dollar"),
        Member("f", "file f"), Member("f/inner.txt", "inside a file"),
        Member("top/d", type: "2", link: "../../outside"), Member("top/d/through.txt", "escaped"),
        Member("top/z.txt", "z"),
    ], in: s)

    // Everything marked: one pass, no complaints, and every name has what belongs to it.
    #expect(try copyOut(of: top, to: "all", in: s).isEmpty)
    #expect(s.read("all/t.txt") == "target content" && s.read("all/h.txt") == "target content")
    #expect(s.read("all/sub/deep link.txt") == "target content")
    #expect(s.read("all/x") == "second, longer") // the last of a name the archive has twice, as tar has it
    #expect(s.read("all/é.txt") == "one character") // the same name to the disk, so the same rule
    #expect(s.read("all/file") == "plain file" && s.read("all/file$") == "dollar file")
    #expect(s.read("all/a$b") == "dollar inside" && s.read("all/$") == "only dollar")
    #expect(s.read("all/f") == "file f")
    #expect(s.read("all/top/z.txt") == "z")
    // Where it is copied to, the link leads to `outside`.
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: s.root.appendingPathComponent("all/top/d").path) == "../../outside")
    #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty) // nothing went through the link
    #expect(Archive.passes.withLock { $0[top.archiveFile.path] } == 1)
    #expect(try FileManager.default.contentsOfDirectory(atPath: s.root.appendingPathComponent("all").path).sorted()
        == ["$", "a$b", "f", "file", "file$", "h.txt", "sub", "t.txt", "top", "x", "é.txt"])

    // One at a time: a hard link without the file it is a name of, the repeated name, "$" at the end
    // (which tar reads as "the name ends here"), a file other entries are listed below, a symlink likewise.
    for (name, content) in [("h.txt", "target content"), ("x", "second, longer"), ("file$", "dollar file"),
                            ("file", "plain file"), ("f", "file f")] {
        #expect(try copyOut(of: top, only: [name], to: "one/\(name)", in: s).isEmpty, "\(name)")
        #expect(s.read("one/\(name)/\(name)") == content, "\(name)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: s.root.appendingPathComponent("one/\(name)").path) == [name])
    }
    #expect(try copyOut(of: top.child("top"), only: ["d"], to: "one/d", in: s).isEmpty)
    try Archive.extract(top.child("sub").child("deep link.txt"), to: s.root.appendingPathComponent("viewed.txt"))
    #expect(s.read("viewed.txt") == "target content")
}

@Test func whatCannotBeUnpackedSaysWhyAndTheRestIsCopied() throws {
    let s = try Sandbox()
    let top = try tarball([
        Member("ok.txt", "ok"),
        Member("lost link.txt", type: "1", link: "nowhere.txt"),
        Member("outside link.txt", type: "1", link: "../outside/secret.txt"),
        Member("Case.txt", "upper"), Member("case.txt", "lower"),
        Member(bytes: Array("latin".utf8) + [0xE9] + Array(".txt".utf8), "not utf-8"),
        Member("z last.txt", "z"),
    ], in: s)
    let errors = try copyOut(of: top, to: "out", in: s)
    func message(_ name: String) -> String { errors.first { $0.source.lastPathComponent == name }?.message ?? "" }
    #expect(errors.count == 5, "\(errors)")
    // tar's own reason for the member, not its closing "Error exit delayed from previous errors."
    #expect(message("lost link.txt").contains("Hard-link target 'nowhere.txt' does not exist"), "\(errors)")
    #expect(message("outside link.txt").contains("'..'"), "\(errors)")
    #expect(message("Case.txt").contains("one at a time") && message("case.txt").contains("one at a time"), "\(errors)")
    #expect(message("latin\u{FFFD}.txt").contains("UTF-8"), "\(errors)")
    #expect(!errors.contains { $0.message.contains("Error exit delayed") })
    #expect(try FileManager.default.contentsOfDirectory(atPath: s.root.appendingPathComponent("out").path).sorted()
        == ["ok.txt", "z last.txt"])
    #expect(s.read("out/ok.txt") == "ok" && s.read("out/z last.txt") == "z")

    // Refused with "Overwrite" chosen: the file that was to be overwritten is still there.
    try s.file("kept/Case.txt", "precious")
    let pair: Transfers.Plan = ["Case.txt", "case.txt"].map { (top.child($0), s.root.appendingPathComponent("kept").child($0)) }
    #expect(Transfers.transfer(.copy, plan: pair, policy: .overwrite).count == 2)
    #expect(s.read("kept/Case.txt") == "precious")

    // Names the disk cannot tell apart, one at a time: each has its own content.
    #expect(try copyOut(of: top, only: ["Case.txt"], to: "upper", in: s).isEmpty)
    #expect(try copyOut(of: top, only: ["case.txt"], to: "lower", in: s).isEmpty)
    #expect(s.read("upper/Case.txt") == "upper" && s.read("lower/case.txt") == "lower")

    // For viewing (F3, Return) the reason is the error.
    #expect(throws: SFTPError.self) {
        try Archive.extract(top.child("lost link.txt"), to: s.root.appendingPathComponent("viewed.txt"))
    }
}

@Test func anEncryptedZipIsListedButNotUnpacked() throws {
    let s = try Sandbox()
    try s.file("secret.txt", "secret")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    process.currentDirectoryURL = s.root
    process.arguments = ["-q", "-P", "password", "locked.zip", "secret.txt"]
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    let top = URL.archive(s.root.appendingPathComponent("locked.zip"))
    #expect(try Archive.list(top, showHidden: true).map(\.name) == ["..", "secret.txt"])
    let errors = try copyOut(of: top, to: "out", in: s)
    #expect(errors.count == 1 && errors.first?.message.contains("encrypted") == true, "\(errors)")
    #expect(try FileManager.default.contentsOfDirectory(atPath: s.root.appendingPathComponent("out").path).isEmpty)
}

@Test func aDateAheadInAnArchiveIsNotTakenForLastYear() throws {
    let s = try Sandbox()
    let ahead = Date().addingTimeInterval(90 * 86_400), soon = Date().addingTimeInterval(3 * 3600)
    let top = try tarball([Member("ahead.txt", "a", modified: ahead), Member("soon.txt", "s", modified: soon)], in: s)
    let items = try Archive.list(top, showHidden: true)
    #expect(abs(items[1].modified!.timeIntervalSince(ahead)) < 61)
    #expect(abs(items[2].modified!.timeIntervalSince(soon)) < 61)
}

@Test func manyMarkedFilesAreOnePassOverTheArchive() throws {
    let s = try Sandbox()
    let top = try tarball((1...30).map { Member("small \($0).txt", "content \($0)") } + [Member("dir/more.txt", "more")], in: s)
    #expect(try copyOut(of: top, to: "out", in: s).isEmpty)
    for number in 1...30 { #expect(s.read("out/small \(number).txt") == "content \(number)") }
    #expect(s.read("out/dir/more.txt") == "more")
    #expect(Archive.passes.withLock { $0[top.archiveFile.path] } == 1)
}

/// "/" and a combining mark after it are one Character, yet the "/" still separates: such a name is no
/// nameless folder, and copying its folder out takes it along.
@Test func aNameStartingWithACombiningMarkStaysInItsFolder() throws {
    let s = try Sandbox()
    let top = try tarball([Member("x//\u{301}y", "fused"), Member("dir/\u{301}z.txt", "mark"), Member("dir/plain.txt", "p")], in: s)
    #expect(try Archive.list(top.child("x"), showHidden: true).map(\.name) == ["..", "\u{301}y"])
    #expect(try copyOut(of: top, to: "out", in: s).isEmpty)
    #expect(s.read("out/x/\u{301}y") == "fused")
    #expect(s.read("out/dir/\u{301}z.txt") == "mark" && s.read("out/dir/plain.txt") == "p")
    // Onto what is already there: the conflicts are skipped, without a nameless folder to recurse into.
    #expect(try copyOut(of: top, to: "out", in: s).isEmpty)
}
