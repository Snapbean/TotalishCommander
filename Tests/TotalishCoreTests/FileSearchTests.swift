import Foundation
import Testing
@testable import TotalishCore

/// Names with everything a shell or `find` could trip over.
private let awkwardNames = [
    "plain.txt", "Report 2026.TXT", "sp ace 'q' \"d\" $HOME `id` & ü文🎉.txt", "[draft] notes.txt", #"back\slash.txt"#,
    "-dash.txt", "sub dir/deep er/in side.txt", "sub dir/other.md",
]

/// "Grösse" with its ö as one scalar (NFC, what a keyboard, git, unzip and Linux produce) and as an o
/// followed by a combining mark (NFD, what Foundation hands to the file system).
private let composed = "Gr\u{F6}sse", decomposed = "Gro\u{308}sse"

/// What `search` finds, as sorted paths below its root.
private func find(_ search: FileSearch) throws -> [String] {
    var found: [URL] = []
    try search.run { found += $0 }
    let prefix = search.root.remotePath + "/"
    return found.map { String($0.remotePath.dropFirst(prefix.count)) }.sorted()
}

/// Runs a search script in `folder` and returns the paths it prints, sorted.
private func paths(printedBy script: String, in folder: URL) throws -> [String] {
    let process = Process()
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    process.currentDirectoryURL = folder
    try Shell.start(process, "/bin/sh", ["-c"], last: script)
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    var output = SearchOutput()
    return output.take(data).sorted()
}

/// Creates a file whose name is exactly these bytes: Foundation would decompose it on the way.
private func createFile(named name: String, in folder: URL, content: String = "x") throws {
    let bytes = Array(folder.path.utf8) + [UInt8(ascii: "/")] + Array(name.utf8) + [0]
    let file = bytes.withUnsafeBufferPointer { $0.withMemoryRebound(to: CChar.self) { fopen($0.baseAddress, "w") } }
    let open = try #require(file)
    fputs(content, open)
    fclose(open)
}

private func wasPwned(_ root: URL) -> Bool {
    let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
    return files.contains { $0.lastPathComponent == "PWNED" }
}

@Test func buildsSearchScripts() {
    let root = URL(fileURLWithPath: "/tmp")
    func lines(_ search: FileSearch) -> [String] { search.script().split(separator: "\n").map(String.init) }
    let locale = #"for l in C.UTF-8 en_US.UTF-8; do if [ "$(LC_ALL=$l locale charmap 2>/dev/null)" = UTF-8 ]; "#
        + "then LC_ALL=$l; export LC_ALL; break; fi; done"

    #expect(lines(FileSearch(root: root, name: "")) == [locale, "command find . -name '.?*' -prune -o -print0", "exit 0"])
    #expect(lines(FileSearch(root: root, name: " ; ", includeHidden: true))[1] == "command find . -print0")
    #expect(lines(FileSearch(root: root, name: "*.JPG; My File?", includeHidden: true))[1]
        == #"command find . \( -iname '*.jpg' -o -iname 'my file?' \) -print0"#)
    // Plain text may occur anywhere in the name, like in the quick filter.
    #expect(lines(FileSearch(root: root, name: "rep", includeHidden: true))[1] == #"command find . \( -iname '*rep*' \) -print0"#)
    // With text: grep names the files where it can end a name with a NUL byte, else find does, file by
    // file, and the text is a regular expression for just itself.
    #expect(lines(FileSearch(root: root, name: "*.txt", text: "it's $HOME")) == [
        locale,
        "if printf x | grep -l --null -e x >/dev/null 2>&1; then",
        #"command find . -name '.?*' -prune -o \( -iname '*.txt' \) -type f -exec grep -l --null -i -F -s -e 'it'\''s $HOME' '{}' +"#,
        "else",
        #"command find . -name '.?*' -prune -o \( -iname '*.txt' \) -type f -exec grep -q -i -s -e 'it'\''s '\\'$HOME' '{}' ';' -print0"#, // `Shell.quote` puts a backslash outside the quotes
        "fi",
        "exit 0",
    ])
    // To find, `[` and `\` are special as well; in a name pattern they stand for themselves.
    #expect(FileSearch.findPattern(#"[a]*\?"#) == #"\[a]*\\?"#)
    // A name or text with an umlaut is looked for composed and decomposed, whichever way it was typed.
    for typed in [composed, decomposed] {
        #expect(FileSearch.spellings(typed).map { Array($0.unicodeScalars) }
            == [Array(composed.unicodeScalars), Array(decomposed.unicodeScalars)])
        let script = FileSearch(root: root, name: typed + "*", text: typed, includeHidden: true).script()
        for wanted in ["-iname 'gr\u{F6}sse*' -o -iname 'gro\u{308}sse*'", "-e 'Gr\u{F6}sse' -e 'Gro\u{308}sse'"] {
            #expect(script.utf8.split(separator: UInt8(ascii: "\n")).contains { $0.contains(wanted.utf8) }, "\(wanted)")
        }
    }
    #expect(FileSearch.spellings("plain").count == 1)
    // A line break in the text would be several texts to grep.
    #expect(FileSearch(root: root, name: "", text: "one\r\ntwo\nthree\r").text == "onetwothree")
}

@Test func collectsSearchOutput() {
    var output = SearchOutput()
    #expect(output.take(Data("./a.txt\0./sub d".utf8)) == ["a.txt"])
    #expect(output.take(Data("ir/b".utf8)) == [])
    #expect(output.take(Data(" c.txt\0".utf8)) == ["sub dir/b c.txt"])
    #expect(output.take(Data()) == [])
    // Not below the folder, not a path the search prints, or not a name to show: dropped.
    let bad = [".", "./", "a.txt", "/etc/passwd", "./../up.txt", "./a/../../up.txt", "./a//b", "./a/./b", "./two\nlines",
               "./tab\there", "./bell\u{7}", "Welcome to host\n./motd.txt",
               // A "/" and the combining mark after it are one Character; the ".." before it still leads out.
               "./../\u{301}x", "./a/../\u{301}x", "./a/..", "./a/\u{301}/../.."]
    #expect(output.take(Data((bad + ["./ok ü文🎉", "./..\u{301}/x", "./...", "./a/..b"]).joined(separator: "\0").utf8) + [0])
        == ["ok ü文🎉", "..\u{301}/x", "...", "a/..b"])
    #expect(output.take(Data([0x2E, 0x2F, 0xFF, 0xFE, 0x00])) == []) // not UTF-8
    // A path cut off when the search was stopped never arrives.
    #expect(output.take(Data("./cut-off".utf8)) == [])

    // The same goes for tidying a path: by byte.
    #expect(Location.normalize("/a/../\u{301}x") == "/\u{301}x")
    #expect(Location.normalize("/a/b/../\u{301}../c/./d//e/") == "/a/\u{301}../c/d/e")
    #expect(Location.normalize("/../..") == "/")
    #expect(Location.normalize("/ü文/🎉 x/..") == "/ü文")
}

@Test func findsFilesByName() throws {
    let s = try Sandbox()
    for name in awkwardNames + [".hidden.txt", ".git/config.txt", "two\nlines.txt"] { try s.file(name) }
    func search(_ name: String, hidden: Bool = false) throws -> [String] {
        try find(FileSearch(root: s.root, name: name, includeHidden: hidden))
    }

    let texts = awkwardNames.filter { $0.lowercased().hasSuffix(".txt") }.sorted()
    #expect(try search("*.txt") == texts)
    #expect(try search("*.TXT;*.md") == (texts + ["sub dir/other.md"]).sorted())
    // Hidden files and what is in hidden folders only on request; a name with a line break never.
    #expect(try search("*.txt", hidden: true) == (texts + [".hidden.txt", ".git/config.txt"]).sorted())
    #expect(try search("config*") == [])
    // Plain text matches anywhere in the name, of folders too; case is ignored.
    #expect(try search("DEEP") == ["sub dir/deep er"])
    #expect(try search("report 20") == ["Report 2026.TXT"])
    #expect(try search("in side.tx?") == ["sub dir/deep er/in side.txt"])
    // What is special to a shell or to find is just a character of the name.
    #expect(try search("[draft]*") == ["[draft] notes.txt"])
    #expect(try search("[a-z]*") == [])
    #expect(try search(#"back\*"#) == [#"back\slash.txt"#])
    #expect(try search("-dash*") == ["-dash.txt"])
    #expect(try search("*'q' \"d\" $HOME `id` & ü文🎉*") == ["sp ace 'q' \"d\" $HOME `id` & ü文🎉.txt"])
    #expect(try search("no such file") == [])
    // No pattern: everything, folders included.
    #expect(try search("") == (awkwardNames + ["sub dir", "sub dir/deep er"]).sorted())
    #expect(try search("$(touch PWNED)';touch PWNED;'`touch PWNED`") == [])
    #expect(!wasPwned(s.root))
}

@Test func findsFilesByContent() throws {
    let s = try Sandbox()
    try s.file("a.txt", "first line\nThe Needle is here\n")
    try s.file("sub dir/b 'q'.md", "needle\n")
    try s.file("sub dir/c.txt", "nothing\n")
    try s.file("needle.txt", "the name is not the content")
    try s.file(".hidden/d.txt", "needle")
    try s.file("regex.txt", "a.c $HOME 'q' \"d\" `id` \\n")
    try s.file("abc.txt", "abc")
    try s.file("option.txt", "a -e b")
    _ = try s.dir("needle folder")
    func search(_ text: String, name: String = "", hidden: Bool = false) throws -> [String] {
        try find(FileSearch(root: s.root, name: name, text: text, includeHidden: hidden))
    }

    #expect(try search("needle") == ["a.txt", "sub dir/b 'q'.md"])
    #expect(try search("NEEDLE IS") == ["a.txt"])
    #expect(try search("needle", name: "*.md") == ["sub dir/b 'q'.md"])
    #expect(try search("needle", hidden: true) == [".hidden/d.txt", "a.txt", "sub dir/b 'q'.md"])
    #expect(try search("not in any file") == [])
    // The text is taken literally: no regular expression, nothing for the shell.
    #expect(try search("a.c") == ["regex.txt"])
    #expect(try search("$HOME 'q' \"d\" `id` \\n") == ["regex.txt"])
    #expect(try search("-e") == ["option.txt"]) // not read as an option
    #expect(try search("$(touch PWNED)';touch PWNED;'`touch PWNED`") == [])
    #expect(!wasPwned(s.root))

    // Where grep can't end a name with a NUL byte (BusyBox), find asks it file by file: the same files.
    for (name, text, expected) in [("", "needle", ["a.txt", "sub dir/b 'q'.md"]), ("*.md", "NEEDLE", ["sub dir/b 'q'.md"]),
                                   ("", "$HOME 'q' \"d\" `id` \\n", ["regex.txt"]), ("", "nowhere", [])] {
        let script = FileSearch(root: s.root, name: name, text: text).script(probe: "false")
        #expect(try paths(printedBy: script, in: s.root) == expected, "\(text)")
    }
}

/// Where grep is asked file by file (BusyBox) the text goes as a regular expression: one that matches
/// the text and nothing else.
@Test func textForTheSlowGrepMatchesOnlyItself() throws {
    #expect(FileSearch.basicRegex(#"a.c*[x]^$\ +?|{1}(z)"#) == #"a\.c\*\[x]\^\$\\ +?|{1}(z)"#)
    #expect(FileSearch.basicRegex("-e plain ö") == "-e plain ö")

    let s = try Sandbox()
    let texts = [
        "a.c", "c*d", "[x-z]", "^start", "end$", #"back\slash"#, #"\."#, #"a\+b"#, #"\(x\)"#, #"x\{2\}"#, #"\<w"#, "a+b?c|d",
        "{1}(z)", "-e", "--null", "-", ".*", "*", "^", "$", "[", "]", #"\"#, "$HOME 'q' \"d\" `id`",
    ]
    for (index, text) in texts.enumerated() { try s.file("\(index).txt", "before \(text) after\n") }
    // What each text would match if it were read as a regular expression.
    try s.file("decoys.txt", ["abc", "cccd", "y", "start", "end", "backslash", ".", "aab", "x", "xx", "w", "ab", "1z", "e",
                              "null", "anything at all"].joined(separator: "\n"))
    for (index, text) in texts.enumerated() {
        // The files with the text literally in them: its own, and those of the texts that contain it.
        let expected = texts.indices.filter { texts[$0].lowercased().contains(text.lowercased()) }.map { "\($0).txt" }.sorted()
        #expect(expected.contains("\(index).txt"))
        let search = FileSearch(root: s.root, name: "", text: text)
        #expect(try paths(printedBy: search.script(probe: "false"), in: s.root) == expected, "slow: \(text)")
        #expect(try paths(printedBy: search.script(), in: s.root) == expected, "fast: \(text)")
    }
}

/// Umlauts: typed composed, stored either way, in upper or lower case.
@Test func findsNamesAndTextBeyondASCII() throws {
    let s = try Sandbox()
    // Names exactly as written here, the way git, unzip or a Linux machine leave them on the disk.
    try createFile(named: composed + " nfc.txt", in: s.root)
    try createFile(named: decomposed + " nfd.txt", in: s.root)
    try createFile(named: "GR\u{D6}SSE upper.txt", in: s.root)
    try Data("Die \(composed) stimmt\n".utf8).write(to: s.root.appendingPathComponent("content nfc.md"))
    try Data("Die \(decomposed) stimmt\n".utf8).write(to: s.root.appendingPathComponent("content nfd.md"))
    try Data("DIE GR\u{D6}SSE STIMMT\n".utf8).write(to: s.root.appendingPathComponent("content upper.md"))
    try Data("Die Grosse stimmt\n".utf8).write(to: s.root.appendingPathComponent("content plain.md"))

    let names = ["GRÖSSE upper.txt", "Grösse nfc.txt", "Grösse nfd.txt"], contents = ["content nfc.md", "content nfd.md", "content upper.md"]
    for typed in [composed, decomposed, "gr\u{F6}sse", "GR\u{D6}SSE"] {
        #expect(try find(FileSearch(root: s.root, name: typed + "*")) == names, "\(Array(typed.unicodeScalars))")
        #expect(try find(FileSearch(root: s.root, name: "", text: typed)) == contents, "\(Array(typed.unicodeScalars))")
        let slow = FileSearch(root: s.root, name: "*.md", text: typed).script(probe: "false")
        #expect(try paths(printedBy: slow, in: s.root) == contents, "\(Array(typed.unicodeScalars))")
    }
    #expect(try find(FileSearch(root: s.root, name: "*ö*")) == names)
    #expect(try find(FileSearch(root: s.root, name: "", text: "文")) == [])
}

/// A command typed with an umlaut arrives as typed, not decomposed (as an argument of `Process` it would).
@Test func commandsKeepTheirUmlauts() throws {
    let s = try Sandbox()
    try Data("\(composed)\n".utf8).write(to: s.root.appendingPathComponent("nfc.txt"))
    #expect(try Shell.run("printf %s 'ö文🎉' | od -An -tx1 | tr -d ' \\n'", in: s.root).output == "c3b6e69687f09f8e89")
    #expect(try Shell.run("grep -c 'Grösse' nfc.txt", in: s.root).output == "1\n")
    #expect(try Shell.run("printf '%s\\n' \"two  words\" 'it'\\''s'; echo end", in: s.root).output == "two  words\nit's\nend\n")
    let ended = try Shell.run("cat; echo done", in: s.root) // no input: the command line is not what it reads
    #expect(ended.output == "done\n" && ended.status == 0)
}

@Test func searchReportsAndStops() throws {
    let s = try Sandbox()
    for index in 0..<3000 { try s.file("folder \(index % 30)/file with a rather long name \(index).txt") }
    _ = try s.dir("locked")
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: s.root.appendingPathComponent("locked").path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: s.root.appendingPathComponent("locked").path) }

    // What can't be read is left out and reported.
    var count = 0
    let said = try FileSearch(root: s.root, name: "*.txt").run { count += $0.count }
    #expect(count == 3000)
    #expect(said.hasPrefix("find:") && said.contains("locked"))
    // Finding nothing, with or without text, is not a failure and nothing to report.
    #expect(try FileSearch(root: s.root.appendingPathComponent("folder 1"), name: "nothing", text: "nowhere").run { _ in } == "")
    #expect(throws: (any Error).self) { try FileSearch(root: s.root.appendingPathComponent("gone"), name: "").run { _ in } }

    // Cancelled while results arrive: no more of them are delivered.
    let progress = TransferProgress()
    var batches = 0
    try FileSearch(root: s.root, name: "*.txt").run(progress: progress) { _ in
        batches += 1
        progress.cancel()
    }
    #expect(batches == 1)
    // Cancelled before it starts.
    try FileSearch(root: s.root, name: "*.txt").run(progress: progress) { _ in batches += 1 }
    #expect(batches == 1)
}

@Test func listsSearchResults() throws {
    let s = try Sandbox()
    let files = try ["b.txt", "sub dir/a 'q'.txt", "sub dir/.hidden", "other/b.txt"].map { try s.file($0, "12345") }
    let folder = try s.dir("sub dir/z folder")
    let gone = s.root.appendingPathComponent("gone.txt")
    let search = FileSearch(root: s.root, name: "")

    let items = try FileSearch.list(files + [folder, gone], in: s.root)
    // Each entry has its own name; the folder it is in is kept beside it, for showing.
    #expect(items.map(\.name) == ["..", "z folder", ".hidden", "a 'q'.txt", "b.txt", "b.txt"])
    #expect(items.map(\.shownIn) == ["", "sub dir/", "sub dir/", "sub dir/", "", "other/"])
    #expect(items.map(\.title) == ["..", "sub dir/z folder", "sub dir/.hidden", "sub dir/a 'q'.txt", "b.txt", "other/b.txt"])
    #expect(items[0].isParentLink && items[0].url == s.root)
    #expect(items[1].isDirectory && items[1].url.path == folder.path)
    #expect(items[4].size == 5 && items[4].modified != nil && !items[4].isDirectory)
    #expect(items[2].isHidden && !items[3].isHidden)
    #expect(items[3].baseName == "a 'q'" && items[3].fileExtension == "txt")
    // Patterns go by the file's name, not by the folder it is in.
    #expect(items.filter(NamePattern("b*").matches).map(\.title) == ["b.txt", "other/b.txt"])
    #expect(items.filter(NamePattern("sub", containing: true).matches).isEmpty)
    // The entries are the files themselves, as the search names them.
    #expect(search.url(for: "sub dir/a 'q'.txt").path == files[1].path)
    #expect(try FileSearch.list([], in: s.root).map(\.name) == [".."])
    // Sorted like a folder, and what was deleted since is gone from the list.
    try FileManager.default.removeItem(at: files[0])
    let descending = try FileSearch.list(files, in: s.root, sort: FileSortOrder(key: .name, ascending: false))
    #expect(descending.map(\.title) == ["..", "other/b.txt", "sub dir/a 'q'.txt", "sub dir/.hidden"])
    // A name that starts with a combining mark: with the "/" before it, it is one Character.
    try createFile(named: "\u{301}x.txt", in: s.root.appendingPathComponent("sub dir"))
    try createFile(named: "\u{301}top.txt", in: s.root)
    let marked = try FileSearch.list([search.url(for: "sub dir/\u{301}x.txt"), search.url(for: "\u{301}top.txt")], in: s.root)
    #expect(marked.map(\.shownIn) == ["", "", "sub dir/"])
    #expect(marked.map(\.name) == ["..", "\u{301}top.txt", "\u{301}x.txt"])
    // In a folder's own listing nothing is shown before the name.
    #expect(try DirectoryLister.list(s.root, showHidden: true).allSatisfy { $0.shownIn.isEmpty && $0.title == $0.name })
}

@Test func searchResultsAreALocation() {
    let local = URL(fileURLWithPath: "/Users/mira/My Files"), remote = URL.remote(host: "workserver", path: "/srv/my data")
    for root in [local, remote] {
        let results = URL.searchResults(in: root)
        #expect(results.isSearch && !results.isRemote && !results.isArchive && !root.isSearch)
        #expect(results.searchRoot.displayPath == root.displayPath && results.searchRoot.isRemote == root.isRemote)
        #expect(results.diskFolder.displayPath == root.displayPath)
        #expect(results.parentDirectory?.displayPath == root.displayPath)
        #expect(results.displayPath == "Found in \(root.displayPath)")
        #expect(results == URL.searchResults(in: results.searchRoot))
        // Typed paths are read in the folder that was searched.
        #expect(Location.parse("sub/a.txt", relativeTo: results) == Location.parse("sub/a.txt", relativeTo: root))
        // Results are not a folder to compare, and not the folder a locked tab stays in.
        #expect(!DirectoryCompare.canCompare(results, URL(fileURLWithPath: "/elsewhere")))
        #expect(!DirectoryCompare.canCompare(URL(fileURLWithPath: "/elsewhere"), results))
        #expect(TabRules.opensNewTab(locked: true, from: root, to: results))
        #expect(!TabRules.opensNewTab(locked: true, from: results, to: results))
    }
    #expect(FileSearch(root: remote, name: "").url(for: "sub dir/a.txt") == .remote(host: "workserver", path: "/srv/my data/sub dir/a.txt"))
    #expect(FileSearch(root: .remote(host: "h", path: "/"), name: "").url(for: "a.txt") == .remote(host: "h", path: "/a.txt"))

    // At the next launch a tab with results is the folder that was searched, if that is on this Mac.
    let saved = SavedTabs(open: [(URL.searchResults(in: local), .default, false), (URL.searchResults(in: remote), .default, false)],
                          active: 1)
    #expect(saved?.tabs.map(\.path) == ["/Users/mira/My Files"])
}

/// A search on a remote machine, without a network: the command line that ssh would carry is run by a
/// local shell, the way sshd runs it (`Shell.loopbackShell`), and the results are listed with the real
/// sftp client against a local sftp-server process (`SFTP.loopbackUsers`). "Remote" paths are folders
/// of the sandbox. One at a time: the stand-in shell is the same for everyone.
@Suite(.serialized) final class RemoteSearchTests {
    /// The shells a remote machine may have as its login shell; fish only where it is installed.
    private static let shells = ["/bin/sh", "/bin/bash", "/bin/zsh", "/opt/homebrew/bin/fish", "/usr/local/bin/fish", "/usr/bin/fish"]
        .filter { FileManager.default.isExecutableFile(atPath: $0) }

    init() {
        SFTP.loopbackUsers.withLock { $0 += 1 }
    }

    deinit {
        SFTP.loopbackUsers.withLock { $0 -= 1 }
        Shell.loopbackShell.withLock { $0 = nil }
    }

    private func remote(_ url: URL) -> URL { .remote(host: SFTP.loopbackHost, path: url.path) }

    @Test func searchesARemoteFolderThroughEveryShell() throws {
        let s = try Sandbox()
        let folder = try s.dir("sp ace 'q' \"d\" $HOME `id` & ü文🎉")
        for name in awkwardNames + [".hidden.txt"] {
            let url = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "the needle 'q' $HOME".write(to: url, atomically: true, encoding: .utf8)
        }
        try createFile(named: composed + " nfc.md", in: folder, content: "Die \(composed) stimmt")
        let root = remote(folder)
        let texts = awkwardNames.filter { $0.lowercased().hasSuffix(".txt") }.sorted()

        #expect(!Self.shells.isEmpty)
        for shell in Self.shells {
            Shell.loopbackShell.withLock { $0 = shell }
            #expect(try find(FileSearch(root: root, name: "*.txt;[draft]*")) == texts, "\(shell)")
            #expect(try find(FileSearch(root: root, name: "*.txt", includeHidden: true)) == ([".hidden.txt"] + texts).sorted(), "\(shell)")
            #expect(try find(FileSearch(root: root, name: "*.md", text: "Needle 'q' $HOME")) == ["sub dir/other.md"], "\(shell)")
            // Beyond ASCII: the needle and the name arrive as they were typed, in either case.
            #expect(try find(FileSearch(root: root, name: "", text: "GR\u{D6}SSE")) == ["Grösse nfc.md"], "\(shell)")
            #expect(try find(FileSearch(root: root, name: "gr\u{F6}sse*")) == ["Grösse nfc.md"], "\(shell)")
            #expect(try find(FileSearch(root: root, name: "*ü文🎉*")) == ["sp ace 'q' \"d\" $HOME `id` & ü文🎉.txt"], "\(shell)")
            #expect(try find(FileSearch(root: root, name: "*'q' \"d\" $HOME `id` & ü文🎉*;$(touch PWNED)", text: "`touch PWNED`'")) == [],
                    "\(shell)")
            // The folder is gone: nothing is searched somewhere else, and the search says so.
            #expect(throws: SFTPError.self, "\(shell)") { try find(FileSearch(root: self.remote(s.root.appendingPathComponent("gone")), name: "")) }
            // A command for the command bar travels the same way.
            let typed = try Shell.run("printf %s 'ö' | od -An -tx1 | tr -d ' \\n'; ls -d sub*", in: root).output
            #expect(typed.hasSuffix("c3b6sub dir\n"), "\(shell)") // a shell may say things of its own first

            // Found there, listed here.
            var found: [URL] = []
            try FileSearch(root: root, name: "other*;grösse*;deep*").run { found += $0 }
            let items = try FileSearch.list(found + [root.child("gone.txt")], in: root)
            #expect(items.map(\.title) == ["..", "sub dir/deep er", "Grösse nfc.md", "sub dir/other.md"], "\(shell)")
            #expect(items.map(\.name) == ["..", "deep er", "Grösse nfc.md", "other.md"], "\(shell)")
            #expect(items.first?.url == root && items.last?.size == 20 && items[1].isDirectory, "\(shell)")
        }
        #expect(!wasPwned(s.root))
    }

    /// What a shell says for itself when it starts is not a complaint of the search.
    @Test func ignoresWhatTheLoginShellSays() throws {
        let s = try Sandbox()
        try s.file("data/a.txt")
        _ = try s.dir("data/locked")
        let locked = s.root.appendingPathComponent("data/locked").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked) }
        let noisy = try s.file("noisy-shell", "#!/bin/sh\necho 'warning: something in your config is deprecated' >&2\nexec /bin/sh \"$@\"\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: noisy.path)
        Shell.loopbackShell.withLock { $0 = noisy.path }

        let root = remote(s.root.appendingPathComponent("data"))
        var found: [URL] = []
        #expect(try FileSearch(root: remote(s.root.appendingPathComponent("data/a.txt").deletingLastPathComponent()), name: "a*")
            .run { found += $0 } .contains("deprecated") == false)
        #expect(found.map(\.lastPathComponent) == ["a.txt"])
        let said = try FileSearch(root: root, name: "").run { _ in }
        #expect(said.hasPrefix("find:") && said.contains("locked") && !said.contains("deprecated"))
    }

    @Test func listsRemoteSearchResults() throws {
        let s = try Sandbox()
        let root = remote(s.root)
        try s.file("b.txt", "12345")
        try s.file("sub dir/a 'q' \"d\" $HOME ü文🎉.txt", "123")
        try s.file("sub dir/not found.txt")
        _ = try s.dir("sub dir/z folder")
        let search = FileSearch(root: root, name: "")
        // The names as the disk has them (it may compose "ü" differently), which is how a search prints them.
        let names = try find(FileSearch(root: s.root, name: "b.txt;a*;z*"))
        #expect(names == ["b.txt", "sub dir/a 'q' \"d\" $HOME ü文🎉.txt", "sub dir/z folder"])
        let found = (names + ["gone/x.txt", "gone.txt"]).map(search.url(for:))

        let items = try FileSearch.list(found, in: root)
        #expect(items.map(\.title) == ["..", "sub dir/z folder", "sub dir/a 'q' \"d\" $HOME ü文🎉.txt", "b.txt"])
        try #require(items.count == 4)
        #expect(items[0].isParentLink && items[0].url == root)
        #expect(items[1].isDirectory && items[1].url == found[2] && items[1].name == "z folder")
        #expect(items[3].size == 5 && items[3].url == found[0] && items[3].modified != nil && items[3].shownIn.isEmpty)
        #expect(items[2].size == 3 && items[2].url == found[1] && items[2].shownIn == "sub dir/")
        #expect(try FileSearch.list([], in: root).map(\.name) == [".."])
    }

    /// sftp cuts a batch line off at 2047 bytes and reads on in the rest as a command of its own, and
    /// "!" runs one on this Mac. A folder so deep that its name continues right there is not asked about.
    @Test func aFolderWithAnOverlongPathRunsNothingOnThisMac() throws {
        let s = try Sandbox()
        let root = remote(s.root)
        try s.file("sub/b.txt", "12345")
        let marker = s.root.appendingPathComponent("PWNED").path
        let hostile = URL.remote(host: SFTP.loopbackHost, path: hostilePath(below: s.root.path, command: "touch \(marker)",
                                                                            at: 2047 - #"-ls -lan ""#.utf8.count))
        let items = try FileSearch.list([hostile.child("report.pdf"), root.child("sub/b.txt")], in: root)
        #expect(!s.exists("PWNED"))
        #expect(items.map(\.title) == ["..", "sub/b.txt"]) // the others are still listed
    }
}

/// A path below `folder` that has "!`command` #" after exactly `offset` bytes.
func hostilePath(below folder: String, command: String, at offset: Int) -> String {
    folder + "/" + String(repeating: "a", count: offset - folder.utf8.count - 1) + "!\(command) #"
}

/// Name and content search on a real machine. Opt-in like `remoteRoundTrip` (same environment variables).
@Test(.enabled(if: ProcessInfo.processInfo.environment["TC_REMOTE_TEST_HOST"] != nil))
func remoteFindFiles() throws {
    let host = ProcessInfo.processInfo.environment["TC_REMOTE_TEST_HOST"]!
    let base = ProcessInfo.processInfo.environment["TC_REMOTE_TEST_DIR"] ?? "/tmp"
    let s = try Sandbox()
    let root = URL.remote(host: host, path: "\(base)/tc-find-\(UUID().uuidString)/sp ace 'q' \"d\" $HOME & ü文🎉")
    let awkward = "sub dir/[draft] it's \"x\" $HOME.txt"
    try SFTP.makeDirectory(root.child("sub dir"))
    try SFTP.makeDirectory(root.child(".hidden"))
    defer { try? SFTP.remove(root.parentDirectory!, isDirectory: true) }
    try SFTP.upload(file: try s.file("a", "The Needle 'q' $HOME\n"), to: root.child(awkward))
    try SFTP.upload(file: try s.file("b", "needle\n"), to: root.child(".hidden/b.txt"))
    try SFTP.upload(file: try s.file("c", "nothing\n"), to: root.child("Other.TXT"))
    try SFTP.upload(file: try s.file("d", "Die \(composed) stimmt\n"), to: root.child(composed + ".md")) // sftp sends the name as it is

    func search(_ name: String, text: String = "", hidden: Bool = false) throws -> [String] {
        try find(FileSearch(root: root, name: name, text: text, includeHidden: hidden))
    }
    #expect(try search("*.txt") == ["Other.TXT", awkward])
    #expect(try search("*.txt", hidden: true) == [".hidden/b.txt", "Other.TXT", awkward])
    #expect(try search("[draft]*;sub") == ["sub dir", awkward])
    #expect(try search("", text: "needle 'q' $home") == [awkward])
    #expect(try search("*.txt", text: "NEEDLE", hidden: true) == [".hidden/b.txt", awkward])
    #expect(try search("GR\u{D6}SSE*") == ["Grösse.md"])
    #expect(try search("", text: "gr\u{F6}sse") == ["Grösse.md"])
    #expect(try search("$(touch PWNED)", text: "`touch PWNED`'") == [])
    #expect(try search("PWNED", hidden: true) == [])

    let items = try FileSearch.list(["Other.TXT", awkward, "sub dir", "gone.txt"].map(FileSearch(root: root, name: "").url(for:)), in: root)
    #expect(items.map(\.title) == ["..", "sub dir", "sub dir/[draft] it's \"x\" $HOME.txt", "Other.TXT"])
    #expect(items[3].size == 8 && items[2].size == 21)

    #expect(throws: SFTPError.self) { try FileSearch(root: root.child("gone"), name: "").run { _ in } }
    #expect(throws: SFTPError.self) { try FileSearch(root: .remote(host: "no-such-host-tc.invalid", path: "/"), name: "").run { _ in } }
    let cancelled = TransferProgress()
    cancelled.cancel()
    var count = 0
    try FileSearch(root: root, name: "").run(progress: cancelled) { count += $0.count }
    #expect(count == 0)
}
