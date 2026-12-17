import Foundation
import os

/// Finds files below a folder by name and, optionally, by the text they contain. The same `find` and
/// `grep` script does the work on this Mac and, over the system `ssh`, on a remote machine.
public struct FileSearch: Sendable {
    /// The folder to search, with everything below it; local or remote.
    public var root: URL
    /// A `NamePattern` like the quick filter's: `*.txt;report*`, or plain text that may occur anywhere
    /// in the name. Empty: every name.
    public var name: String
    /// Text the file must contain, case ignored. Empty: the name alone decides, and folders are found too.
    /// One line: to grep, a line break would separate several texts.
    public var text: String
    /// Without it, names starting with a dot are left out, and folders so named are not looked into.
    public var includeHidden: Bool

    public init(root: URL, name: String, text: String = "", includeHidden: Bool = false) {
        self.root = root
        self.name = name
        self.text = String(String.UnicodeScalarView(text.unicodeScalars.filter { $0 != "\n" && $0 != "\r" }))
        self.includeHidden = includeHidden
    }

    /// How to tell whether `grep` can end the names it prints with a NUL byte (GNU and BSD: yes, BusyBox: no).
    static let nullProbe = "printf x | grep -l --null -e x"

    /// The search as a POSIX sh script, to be run in the folder to search. It prints each path it finds
    /// as "./sub/name" followed by a NUL byte. Every word that comes from the user is quoted with
    /// `Shell.quote`; `find` and `grep` are used in ways that GNU, BSD and BusyBox share.
    /// `probe` is `nullProbe`, except in tests.
    func script(probe: String = nullProbe) -> String {
        var find = "command find ."
        if !includeHidden { find += " -name \(Shell.quote(".?*")) -prune -o" }
        // A name may be stored composed ("ö") or decomposed ("o" and a combining mark), depending on
        // what created the file; both are the same name to the user, and both are looked for.
        let names = NamePattern(name, containing: true).patterns.flatMap(Self.spellings)
            .map { "-iname \(Shell.quote(Self.findPattern($0)))" }
        if !names.isEmpty { find += " \\( \(names.joined(separator: " -o ")) \\)" }

        // A UTF-8 locale, where there is one: without it, upper and lower case are the same letter only
        // within ASCII. An app has no LANG, and neither has a command run over ssh on many machines.
        var lines = ["for l in C.UTF-8 en_US.UTF-8; do if [ \"$(LC_ALL=$l locale charmap 2>/dev/null)\" = UTF-8 ]; "
                     + "then LC_ALL=$l; export LC_ALL; break; fi; done"]
        if text.isEmpty {
            lines.append("\(find) -print0")
        } else {
            // The text is taken literally (-F), case ignored, in either spelling; grep keeps quiet about
            // files it may not read (-s). Where grep can end a name with a NUL byte (--null) it is handed
            // many files at once and names the ones with the text; where not, it is asked file by file,
            // which is slow, and find prints the name. That grep is BusyBox's, whose -F ignores case for
            // ASCII letters only: there the text goes as a regular expression that matches just itself.
            let spellings = Self.spellings(text)
            let grep = "-i -F -s " + spellings.map { "-e \(Shell.quote($0))" }.joined(separator: " ")
            let slow = "-i -s " + spellings.map { "-e \(Shell.quote(Self.basicRegex($0)))" }.joined(separator: " ")
            lines += [
                "if \(probe) >/dev/null 2>&1; then",
                "\(find) -type f -exec grep -l --null \(grep) \(Shell.quote("{}")) +",
                "else",
                "\(find) -type f -exec grep -q \(slow) \(Shell.quote("{}")) \(Shell.quote(";")) -print0",
                "fi",
            ]
        }
        // find fails when a folder can't be read or grep found nothing in some files; neither is a failure.
        lines.append("exit 0")
        return lines.joined(separator: "\n")
    }

    /// `text` composed and decomposed (NFC and NFD), or once when that is the same.
    static func spellings(_ text: String) -> [String] {
        let composed = text.precomposedStringWithCanonicalMapping, decomposed = text.decomposedStringWithCanonicalMapping
        return composed.unicodeScalars.elementsEqual(decomposed.unicodeScalars) ? [composed] : [composed, decomposed]
    }

    /// `text` as a basic regular expression (what grep reads without -F) that matches exactly `text`:
    /// the characters that are special there (`\ . * [ ^ $`) get a backslash, and no other does, since
    /// `\+`, `\?`, `\|`, `\{` and `\(` are operators to GNU and BusyBox.
    static func basicRegex(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if "\\.*[^$".unicodeScalars.contains(scalar) { result.append("\\") }
            result.append(scalar)
        }
        return String(result)
    }

    /// A `NamePattern` glob as `find` reads it: there `[` and `\` are special too, here they are not.
    static func findPattern(_ glob: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in glob.unicodeScalars {
            if scalar == "[" || scalar == "\\" { result.append("\\") }
            result.append(scalar)
        }
        return String(result)
    }

    /// Runs the search and waits for it. Blocks: call it off the main thread. `found` gets the files as
    /// they turn up, in batches. Cancelling `progress` terminates the search; what was found until then stays.
    /// Returns what `find` and `grep` complained about (folders that may not be read).
    /// Throws when the folder can't be searched or the remote machine can't be reached.
    @discardableResult
    public func run(progress: TransferProgress? = nil, found: ([URL]) -> Void) throws -> String {
        let process = Process()
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        // The complaints are read as they come, so that they can't fill their pipe and hold up the search;
        // only the first few are kept.
        let complaints = OSAllocatedUnfairLock(initialState: Data())
        errors.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            complaints.withLock { if $0.count < 4000 { $0.append(data) } }
        }
        defer { errors.fileHandleForReading.readabilityHandler = nil }
        // The script goes by way of `Shell.start`, not as an argument of the process: it has to arrive
        // with its umlauts as they were typed.
        if root.isRemote {
            // Whatever the login shell there is, the script is read by sh.
            let remote = Shell.remote(root.host!)
            try Shell.start(process, remote.executable, remote.arguments,
                            last: Shell.remoteCommand("sh -c \(Shell.quote(script()))", in: root.remotePath))
        } else {
            process.currentDirectoryURL = root
            try Shell.start(process, "/bin/sh", ["-c"], last: script())
        }
        // The process leads its own process group, so this also ends the find and grep it started.
        progress?.onInterrupt { kill(-process.processIdentifier, SIGTERM) }
        defer { progress?.onInterrupt(nil) }

        var paths = SearchOutput()
        while case let chunk = output.fileHandleForReading.availableData, !chunk.isEmpty {
            if progress?.isCancelled == true { break } // what the search had still in the pipe is not wanted any more
            let urls = paths.take(chunk).map(url(for:))
            if !urls.isEmpty { found(urls) }
        }
        process.waitUntilExit()
        let said = String(decoding: complaints.withLock { $0 }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        // The script itself ends with 0. Anything else: the folder is gone (the cd before the script failed),
        // there is no sh, or ssh, which reports its own failures with 255. A search that was cancelled just ends.
        if process.terminationStatus != 0, progress?.isCancelled != true {
            guard root.isRemote, process.terminationStatus == 255 else {
                throw SFTPError(message: "Cannot search \(root.displayPath)\(said.isEmpty ? "." : ":\n\(said)")")
            }
            throw SFTPError(message: "\(root.host!): \(said.isEmpty ? "connection failed" : said)", isConnectionFailure: true)
        }
        // Only what find and grep said: a shell may have things of its own to say when it starts.
        return said.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("find:") || $0.hasPrefix("grep:") }
            .joined(separator: "\n")
    }

    /// The file a path printed by the search stands for.
    func url(for path: String) -> URL {
        root.isRemote ? .remote(host: root.host!, path: Location.normalize(root.remotePath + "/" + path))
                      : URL(fileURLWithPath: (root.path as NSString).appendingPathComponent(path))
    }

    // MARK: - Results as a listing

    /// The files of `found` that still exist, as a panel lists them ("feed to panel"): ".." first, which
    /// leads back to `root`, the folder that was searched, then folders and files sorted by `sort`.
    /// Each has its own name, and its folder below `root` as `shownIn`. Blocks, for remote files with
    /// one sftp round trip.
    public static func list(_ found: [URL], in root: URL, sort: FileSortOrder = .default) throws -> [FileItem] {
        var items: [FileItem]
        if root.isRemote {
            let wanted = Set(found)
            let folders = Array(Set(found.compactMap(\.parentDirectory)))
            // "-": a folder that is gone by now doesn't end the batch. One whose path is too long for sftp
            // is left out: a single such folder must not keep the others from being listed.
            let commands = try folders.map { "-ls -lan \(try SFTP.quote($0.remotePath))" }.filter(SFTP.fits)
            let out = commands.isEmpty ? "" : try SFTP.run(root.host!, commands)
            items = SFTPListing.parse(out, in: root, listed: folders).filter { wanted.contains($0.url) }
        } else {
            items = found.compactMap { url in
                var st = stat()
                guard lstat(url.path, &st) == 0 else { return nil }
                let name = url.lastPathComponent
                let modified = Date(timeIntervalSince1970:
                    TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0)
                return FileItem(url: url, name: name,
                                isDirectory: (st.st_mode & S_IFMT) == S_IFDIR,
                                isHidden: name.hasPrefix("."),
                                size: Int64(st.st_size),
                                modified: modified)
            }
        }
        // Cut by bytes, as the file system reads a path: a "/" and a combining mark that starts the name
        // after it are one Character.
        let prefix = Array((root.remotePath.hasSuffix("/") ? root.remotePath : root.remotePath + "/").utf8)
        items = items.map { item in
            let folder = item.url.remotePath.utf8.dropLast(item.name.utf8.count)
            return FileItem(url: item.url, name: item.name, isDirectory: item.isDirectory, isHidden: item.isHidden,
                            size: item.size, modified: item.modified, isSymlink: item.isSymlink, isDateOnly: item.isDateOnly,
                            shownIn: folder.starts(with: prefix) ? String(decoding: folder.dropFirst(prefix.count), as: UTF8.self) : "")
        }
        return [FileItem(url: root, name: "..", isDirectory: true, isHidden: false, size: 0, modified: nil,
                         isParentLink: true)] + sort.sorted(items)
    }
}

/// Puts what a search prints (see `FileSearch.script`) back together into paths, in whatever pieces
/// it arrives. The names come from a disk, maybe on another machine, and are not to be trusted: a path
/// counts only when it is UTF-8, starts with "./", stays below the folder and has no control character
/// in it. Anything else is dropped.
struct SearchOutput {
    private var rest = Data()

    /// The paths that `chunk` completes, without their "./".
    mutating func take(_ chunk: Data) -> [String] {
        rest.append(chunk)
        var paths: [String] = []
        var cursor = rest.startIndex
        while let end = rest[cursor...].firstIndex(of: 0) {
            let record = rest[cursor..<end]
            cursor = rest.index(after: end)
            guard record.starts(with: "./".utf8),
                  let path = String(bytes: record.dropFirst(2), encoding: .utf8),
                  !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { continue }
            // By byte, as the file system reads the path: a "/" and a combining mark after it are one
            // Character, yet the "/" still separates, and what follows it may be "..".
            let parts = record.dropFirst(2).split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
            guard !parts.contains(where: { $0.isEmpty || $0.elementsEqual(".".utf8) || $0.elementsEqual("..".utf8) }) else { continue }
            paths.append(path)
        }
        if cursor != rest.startIndex {
            rest.removeSubrange(rest.startIndex..<cursor)
        }
        return paths
    }
}
