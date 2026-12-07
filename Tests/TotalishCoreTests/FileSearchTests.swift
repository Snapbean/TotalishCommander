import Foundation
import Testing
@testable import TotalishCore

/// Names with everything a shell or `find` could trip over.
private let awkwardNames = [
    "plain.txt", "Report 2026.TXT", "sp ace 'q' \"d\" $HOME `id` & ü文🎉.txt", "[draft] notes.txt", #"back\slash.txt"#,
    "-dash.txt", "sub dir/deep er/in side.txt", "sub dir/other.md",
]

/// What `search` finds, as sorted paths below its root.
private func find(_ search: FileSearch) throws -> [String] {
    var found: [URL] = []
    try search.run { found += $0 }
    let prefix = search.root.path + "/"
    return found.map { String($0.path.dropFirst(prefix.count)) }.sorted()
}

/// The shells a remote machine may run the command line with; fish only where it is installed.
private let shells = ["/bin/sh", "/bin/bash", "/bin/zsh", "/opt/homebrew/bin/fish", "/usr/local/bin/fish", "/usr/bin/fish"]
    .filter { FileManager.default.isExecutableFile(atPath: $0) }

/// The search's command line for a remote machine, run by `shell` the way sshd runs it.
private func find(_ search: FileSearch, through shell: String, from elsewhere: URL) throws -> [String] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: shell)
    process.arguments = ["-c", Shell.remoteCommand(search.command, in: search.root.path)]
    process.currentDirectoryURL = elsewhere
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    var output = SearchOutput()
    return output.take(data).sorted()
}

private func wasPwned(_ root: URL) -> Bool {
    let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
    return files.contains { $0.lastPathComponent == "PWNED" }
}

@Test func buildsSearchCommandLines() {
    let root = URL(fileURLWithPath: "/tmp")
    #expect(FileSearch(root: root, name: "").command == "command find . -name '.?*' -prune -o -print0")
    #expect(FileSearch(root: root, name: " ; ", includeHidden: true).command == "command find . -print0")
    #expect(FileSearch(root: root, name: "*.JPG; My File?", includeHidden: true).command
        == #"command find . \( -iname '*.jpg' -o -iname 'my file?' \) -print0"#)
    // Plain text may occur anywhere in the name, like in the quick filter.
    #expect(FileSearch(root: root, name: "rep", includeHidden: true).command == #"command find . \( -iname '*rep*' \) -print0"#)
    #expect(FileSearch(root: root, name: "*.txt", text: "it's $HOME").command
        == #"command find . -name '.?*' -prune -o \( -iname '*.txt' \) -type f -exec grep -l -i -F -s --null -e 'it'\''s $HOME' '{}' +"#)
    #expect(FileSearch(root: root, name: "", text: "x", includeHidden: true).command
        == "command find . -type f -exec grep -l -i -F -s --null -e 'x' '{}' +")
    // To find, `[` and `\` are special as well; in a name pattern they stand for themselves.
    #expect(FileSearch.findPattern(#"[a]*\?"#) == #"\[a]*\\?"#)
}

@Test func collectsSearchOutput() {
    var output = SearchOutput()
    #expect(output.take(Data("./a.txt\0./sub d".utf8)) == ["a.txt"])
    #expect(output.take(Data("ir/b".utf8)) == [])
    #expect(output.take(Data(" c.txt\0".utf8)) == ["sub dir/b c.txt"])
    #expect(output.take(Data()) == [])
    // Not below the folder, not a path the search prints, or not a name to show: dropped.
    let bad = [".", "./", "a.txt", "/etc/passwd", "./../up.txt", "./a/../../up.txt", "./a//b", "./a/./b", "./two\nlines",
               "./tab\there", "./bell\u{7}", "Welcome to host\n./motd.txt"]
    #expect(output.take(Data((bad + ["./ok ü文🎉"]).joined(separator: "\0").utf8) + [0]) == ["ok ü文🎉"])
    #expect(output.take(Data([0x2E, 0x2F, 0xFF, 0xFE, 0x00])) == []) // not UTF-8
    // A path cut off when the search was stopped never arrives.
    #expect(output.take(Data("./cut-off".utf8)) == [])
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
}

/// What a remote machine is sent, run by each shell it may have as its login shell.
@Test func searchCommandLineWorksInEveryShell() throws {
    let s = try Sandbox()
    let root = try s.dir("sp ace 'q' \"d\" $HOME `id` & ü文🎉")
    let elsewhere = try s.dir("elsewhere")
    for name in awkwardNames + [".hidden.txt"] {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "the needle 'q' $HOME".write(to: url, atomically: true, encoding: .utf8)
    }
    let texts = awkwardNames.filter { $0.lowercased().hasSuffix(".txt") }.sorted()
    for shell in shells {
        #expect(try find(FileSearch(root: root, name: "*.txt;[draft]*"), through: shell, from: elsewhere) == texts, "\(shell)")
        #expect(try find(FileSearch(root: root, name: "*.md", text: "Needle 'q' $HOME"), through: shell, from: elsewhere)
            == ["sub dir/other.md"], "\(shell)")
        #expect(try find(FileSearch(root: root, name: "*'q' \"d\" $HOME `id` & ü文🎉*;$(touch PWNED)", text: "`touch PWNED`'"),
                         through: shell, from: elsewhere) == [], "\(shell)")
        // The folder is gone: nothing is searched somewhere else.
        let gone = FileSearch(root: s.root.appendingPathComponent("gone"), name: "")
        #expect(try find(gone, through: shell, from: elsewhere) == [], "\(shell)")
    }
    #expect(!wasPwned(s.root))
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
    #expect(said.contains("locked"))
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
    let files = try ["b.txt", "sub dir/a 'q'.txt", "sub dir/.hidden"].map { try s.file($0, "12345") }
    let folder = try s.dir("sub dir/z folder")
    let gone = s.root.appendingPathComponent("gone.txt")
    let search = FileSearch(root: s.root, name: "")

    let items = try FileSearch.list(files + [folder, gone], in: s.root)
    #expect(items.map(\.name) == ["..", "sub dir/z folder", "b.txt", "sub dir/.hidden", "sub dir/a 'q'.txt"])
    #expect(items[0].isParentLink && items[0].url == s.root)
    #expect(items[1].isDirectory && items[1].url.path == folder.path)
    #expect(items[2].size == 5 && items[2].modified != nil && !items[2].isDirectory)
    #expect(items[3].isHidden && !items[4].isHidden)
    #expect(items[4].baseName == "sub dir/a 'q'" && items[4].fileExtension == "txt")
    // The entries are the files themselves, as the search names them.
    #expect(search.url(for: "sub dir/a 'q'.txt").path == files[1].path)
    #expect(try FileSearch.list([], in: s.root).map(\.name) == [".."])
    // Sorted like a folder, and what was deleted since is gone from the list.
    try FileManager.default.removeItem(at: files[0])
    let bySize = try FileSearch.list(files, in: s.root, sort: FileSortOrder(key: .name, ascending: false))
    #expect(bySize.map(\.name) == ["..", "sub dir/a 'q'.txt", "sub dir/.hidden"])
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

/// The results of a search on a remote machine, listed with the real sftp client against a local
/// sftp-server process instead of ssh (`SFTP.loopbackUsers`): "remote" paths are folders of the sandbox.
@Suite final class RemoteSearchResultsTests {
    init() {
        SFTP.loopbackUsers.withLock { $0 += 1 }
    }

    deinit {
        SFTP.loopbackUsers.withLock { $0 -= 1 }
    }

    @Test func listsRemoteSearchResults() throws {
        let s = try Sandbox()
        let root = URL.remote(host: SFTP.loopbackHost, path: s.root.path)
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
        #expect(items.map(\.name) == ["..", "sub dir/z folder", "b.txt", "sub dir/a 'q' \"d\" $HOME ü文🎉.txt"])
        try #require(items.count == 4)
        #expect(items[0].isParentLink && items[0].url == root)
        #expect(items[1].isDirectory && items[1].url == found[2])
        #expect(items[2].size == 5 && items[2].url == found[0] && items[2].modified != nil)
        #expect(items[3].size == 3 && items[3].url == found[1])
        #expect(try FileSearch.list([], in: root).map(\.name) == [".."])
    }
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

    func search(_ name: String, text: String = "", hidden: Bool = false) throws -> [String] {
        var found: [URL] = []
        try FileSearch(root: root, name: name, text: text, includeHidden: hidden).run { found += $0 }
        return found.map { String($0.remotePath.dropFirst(root.remotePath.count + 1)) }.sorted()
    }
    #expect(try search("*.txt") == ["Other.TXT", awkward])
    #expect(try search("*.txt", hidden: true) == [".hidden/b.txt", "Other.TXT", awkward])
    #expect(try search("[draft]*;sub") == ["sub dir", awkward])
    #expect(try search("", text: "needle 'q' $home") == [awkward])
    #expect(try search("*.txt", text: "NEEDLE", hidden: true) == [".hidden/b.txt", awkward])
    #expect(try search("$(touch PWNED)", text: "`touch PWNED`'") == [])
    #expect(try search("PWNED", hidden: true) == [])

    let items = try FileSearch.list(["Other.TXT", awkward, "sub dir", "gone.txt"].map(FileSearch(root: root, name: "").url(for:)), in: root)
    #expect(items.map(\.name) == ["..", "sub dir", "Other.TXT", awkward])
    #expect(items[2].size == 8 && items[3].size == 21)

    #expect(throws: SFTPError.self) { try FileSearch(root: .remote(host: "no-such-host-tc.invalid", path: "/"), name: "").run { _ in } }
    let cancelled = TransferProgress()
    cancelled.cancel()
    var count = 0
    try FileSearch(root: root, name: "").run(progress: cancelled) { count += $0.count }
    #expect(count == 0)
}
