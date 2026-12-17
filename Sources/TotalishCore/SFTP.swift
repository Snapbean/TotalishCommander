import Foundation
import os

public struct SFTPError: LocalizedError, Sendable {
    public let message: String
    /// ssh itself failed (exit 255: unreachable, auth, host key), as opposed to a failed sftp command.
    public var isConnectionFailure = false
    public var errorDescription: String? { message }
}

/// Thin wrapper around the system `sftp` client, so ~/.ssh/config, keys, agents and Tailscale SSH all just work.
/// Connections to a host are shared (ControlMaster), making each command a quick round trip.
/// All calls block: run them off the main thread.
public enum SFTP {
    /// The folder for the sockets of shared connections, made if it is missing; nil when it is not private.
    /// Unix socket paths must stay under 104 bytes, hence a short folder in /tmp. Anyone on this Mac can
    /// make it there first, and ssh trusts whatever socket it finds, without looking at a host key: so only
    /// a real folder that belongs to `owner` and is closed to everyone else will do. Once it is there, /tmp
    /// lets nobody else move or delete it. Looked at for every connection, as macOS may clean up /tmp.
    static func controlDirectory(at path: String = "/tmp/tc-\(getuid())", owner: uid_t = getuid()) -> String? {
        mkdir(path, 0o700) // fails when something is there already: what that is shows next
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR, st.st_uid == owner, st.st_mode & 0o077 == 0 else {
            return nil
        }
        return path
    }

    static var sshOptions: [String] { sshOptions(sharingIn: controlDirectory()) }

    /// Without a folder for the sockets, every command makes a connection of its own: slower, but safe.
    static func sshOptions(sharingIn controlDirectory: String?) -> [String] {
        let sharing = controlDirectory.map {
            ["-o", "ControlMaster=auto", "-o", "ControlPath=\($0)/%C", "-o", "ControlPersist=300"]
        } ?? ["-o", "ControlMaster=no", "-o", "ControlPath=none"]
        return [
            "-o", "BatchMode=yes",            // never prompt: there is no terminal to answer
            "-o", "ConnectTimeout=10",
            "-o", "ServerAliveInterval=15",
        ] + sharing
    }

    /// Test seam, zero unless tests raise it (the app never does): while it is above zero, `loopbackHost`
    /// is served by a local sftp-server process on this Mac instead of ssh, so tests can drive the real
    /// sftp client without a network. Nothing listens anywhere; the server talks to sftp over a pipe.
    /// A count, not a switch: tests that use it run side by side, each adds one and takes it away again.
    static let loopbackUsers = OSAllocatedUnfairLock(initialState: 0)
    static let loopbackHost = "sftp-loopback"

    private static func connection(to host: String) -> [String] {
        if host == loopbackHost, loopbackUsers.withLock({ $0 > 0 }) { return ["-D", "/usr/libexec/sftp-server"] }
        return sshOptions + ["--", host] // "--": a host is never read as an option
    }

    /// sftp reads a batch into a buffer of 2048 bytes, line break and end included. It cuts a longer line
    /// and runs the rest as a command of its own ("!…" runs on this Mac).
    private static let longestCommand = 2046

    /// Whether sftp reads `command` in one piece.
    static func fits(_ command: String) -> Bool { command.utf8.count <= longestCommand }

    private static func checkLength(_ commands: [String]) throws {
        guard let long = commands.first(where: { !fits($0) }) else { return }
        let path = long.drop { $0 != "\"" }.dropFirst().prefix(100)
        throw SFTPError(message: "The path \"\(path)…\" is too long to be sent over SFTP.")
    }

    /// Runs sftp batch commands against `host` and returns stdout. None is run when one of them is too long.
    /// `onCommand` is called as each command starts (sftp echoes "sftp> <command>" in batch mode).
    @discardableResult
    /// Cancelling or pausing `progress` terminates the sftp process, which stops the batch and leaves
    /// the file in flight partly written. (An interrupt signal would not do: sftp then reports an
    /// upload as done and goes on with the next command.)
    static func run(_ host: String, _ commands: [String], progress: TransferProgress? = nil,
                    onCommand: ((Int) -> Void)? = nil) throws -> String {
        try checkLength(commands)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sftp")
        process.arguments = ["-q", "-b", "-"] + connection(to: host)
        // An app has no LANG, and without a UTF-8 locale sftp prints "ö" in a listing as "\303\266".
        // LANG, as Terminal sets it, rather than LC_ALL: ssh sends both to the host (SendEnv LANG LC_*
        // in macOS's ssh_config), and LANG does not override the locale settings there.
        // The rest of the environment stays: ssh needs SSH_AUTH_SOCK, HOME and the like.
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = nil
        environment["LC_CTYPE"] = nil
        environment["LANG"] = "en_US.UTF-8"
        process.environment = environment
        let input = Pipe(), output = Pipe()
        // stderr goes to a file so neither pipe can fill up and block the child while we read the other.
        let errorFile = FileManager.default.temporaryDirectory.appendingPathComponent("tc-sftp-\(UUID().uuidString).err")
        FileManager.default.createFile(atPath: errorFile.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: errorFile) }
        let errors = try FileHandle(forWritingTo: errorFile)
        defer { try? errors.close() }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        progress?.onInterrupt { process.terminate() }
        defer { progress?.onInterrupt(nil) }
        input.fileHandleForWriting.write(commands.joined(separator: "\n").data(using: .utf8)! + Data("\n".utf8))
        try? input.fileHandleForWriting.close()
        var out = Data()
        var pending = Data()
        var started = 0
        let promptPrefix = Data("sftp> ".utf8)
        while case let chunk = output.fileHandleForReading.availableData, !chunk.isEmpty {
            out.append(chunk)
            guard let onCommand else { continue }
            pending.append(chunk)
            var cursor = pending.startIndex
            while let newline = pending[cursor...].firstIndex(of: UInt8(ascii: "\n")) {
                if pending[cursor..<newline].starts(with: promptPrefix) {
                    onCommand(started)
                    started += 1
                }
                cursor = pending.index(after: newline)
            }
            if cursor != pending.startIndex {
                pending.removeSubrange(pending.startIndex..<cursor)
            }
        }
        process.waitUntilExit()
        let err = (try? Data(contentsOf: errorFile)) ?? Data()
        let stdout = String(decoding: out, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            let connection = process.terminationStatus == 255
            throw SFTPError(message: describe(String(decoding: err, as: UTF8.self), host: host, connection: connection),
                            isConnectionFailure: connection)
        }
        return stdout
    }

    private static func describe(_ stderr: String, host: String, connection: Bool) -> String {
        let lines = stderr.split(separator: "\n").map(String.init).filter { !$0.isEmpty && !$0.hasPrefix("sftp>") }
        let text = lines.joined(separator: "\n")
        if connection {
            return "\(host): \(text.isEmpty ? "connection refused" : text)\n\n"
                + "Make sure `ssh \(host)` works in Terminal without a password prompt (SSH key or Tailscale SSH, host key accepted)."
        }
        return text.isEmpty ? "\(host): sftp failed" : text
    }

    /// Quotes a path for an sftp batch command. A batch is read line by line and no quoting keeps a line
    /// break inside a path: what follows it would be a command of its own ("!…" runs on this Mac).
    /// So such a path is refused, before anything of the batch runs.
    /// By scalar, not by Character: "\r\n" is one Character, and so is a quote with a combining accent,
    /// which would end the quoted path all the same.
    static func quote(_ path: String) throws -> String {
        var quoted = String.UnicodeScalarView()
        for scalar in path.unicodeScalars {
            guard scalar != "\n", scalar != "\r" else {
                let shown = path.split(whereSeparator: \.isNewline).joined(separator: "⏎")
                throw SFTPError(message: "\"\(shown)\" has a line break in its name, which cannot be sent over SFTP.")
            }
            if scalar == "\\" || scalar == "\"" { quoted.append("\\") }
            quoted.append(scalar)
        }
        return "\"\(String(quoted))\""
    }

    // MARK: - Queries

    public static func home(host: String) throws -> URL {
        let out = try run(host, ["pwd"])
        guard let line = out.split(separator: "\n").first(where: { $0.hasPrefix("Remote working directory: ") }) else {
            throw SFTPError(message: "\(host): could not determine home folder")
        }
        return .remote(host: host, path: String(line.dropFirst("Remote working directory: ".count)))
    }

    public static func list(_ directory: URL, showHidden: Bool, sort: FileSortOrder = .default) throws -> [FileItem] {
        let out = try run(directory.host!, ["ls -lan \(quote(directory.remotePath))"])
        var items = SFTPListing.parse(out, in: directory, listed: [directory]).filter { showHidden || !$0.isHidden }
        items = sort.sorted(items)
        if let parent = directory.parentDirectory {
            items.insert(FileItem(url: parent, name: "..", isDirectory: true, isHidden: false, size: 0,
                                  modified: nil, isParentLink: true), at: 0)
        }
        return items
    }

    /// Everything below `root`, listing one directory level per round trip.
    public static func listTree(_ root: URL) throws -> [FileItem] {
        var result: [FileItem] = []
        var level = [root]
        while !level.isEmpty {
            try Task.checkCancellation()
            let out = try run(root.host!, level.map { "ls -lan \(try quote($0.remotePath))" })
            let items = SFTPListing.parse(out, in: root, listed: level)
            result += items
            level = items.filter(\.isDirectory).map(\.url)
        }
        return result
    }

    /// Current size of a (possibly still growing) remote file.
    static func size(of url: URL) throws -> Int64? {
        let out = try run(url.host!, ["ls -lan \(quote(url.remotePath))"])
        let parent = url.parentDirectory ?? url
        return SFTPListing.parse(out, in: parent, listed: [parent]).first?.size
    }

    /// The entry for `url`, or nil when it doesn't exist.
    public static func item(at url: URL) throws -> FileItem? {
        guard let parent = url.parentDirectory else {
            return FileItem(url: url, name: "/", isDirectory: true, isHidden: false, size: 0, modified: nil)
        }
        do {
            return try list(parent, showHidden: true).first { !$0.isParentLink && $0.name == url.lastPathComponent }
        } catch {
            if try !isDirectory(parent) { return nil } // parent missing → item missing
            throw error
        }
    }

    public static func isDirectory(_ url: URL) throws -> Bool {
        let command = "cd \(try quote(url.remotePath))"
        try checkLength([command]) // not an answer of the server
        do {
            try run(url.host!, [command])
            return true
        } catch let e as SFTPError where !e.isConnectionFailure {
            return false // cd failed on the server: not a directory (or missing)
        }
    }

    // MARK: - Changes

    /// Copies a remote file to the local `target`.
    public static func download(_ source: URL, to target: URL) throws {
        try run(source.host!, ["get -p \(quote(source.remotePath)) \(quote(target.path))"])
    }

    /// Uploads one local file to `target`, replacing it if it exists.
    static func upload(file: URL, to target: URL) throws {
        try run(target.host!, ["put -p \(quote(file.path)) \(quote(target.remotePath))"])
    }

    /// Creates `directories` (parents first) on `host` and uploads local files, all in one session.
    /// A symbolic link is not sent: `put` follows it and would send the file it points at, wherever
    /// that is, or stop the whole batch at a link to a folder. Returns the links that were left out.
    static func upload(_ files: [FileCopy], creating directories: [URL], host: String,
                       progress: TransferProgress) throws -> [TransferError] {
        func isLink(_ file: FileCopy) -> Bool { // attributesOfItem looks at the link, not through it
            (try? FileManager.default.attributesOfItem(atPath: file.from.path))?[.type] as? FileAttributeType == .typeSymbolicLink
        }
        let links = files.filter(isLink)
        try runCopies(host: host, setup: directories.map { "-mkdir \(try quote($0.remotePath))" },
                      files: files.filter { !isLink($0) },
                      command: { "\($1 ? "reput" : "put") -p \(try quote($0.from.path)) \(try quote($0.to.remotePath))" },
                      progress: progress)
        return links.map {
            progress.skip($0.size)
            return TransferError(source: $0.from, message: linkRefusal)
        }
    }

    static let linkRefusal = "Symbolic links cannot be sent over SFTP."

    /// Downloads remote files (target folders must exist), all in one session.
    static func download(_ files: [FileCopy], host: String, progress: TransferProgress) throws {
        try runCopies(host: host, setup: [], files: files,
                      command: { "\($1 ? "reget" : "get") -p \(try quote($0.from.remotePath)) \(try quote($0.to.path))" },
                      progress: progress)
    }

    /// Runs one put/get per file in a single batch; sftp's command echo marks when each file starts.
    /// After a pause or a lost connection the batch starts again at the file that was in flight, and
    /// `command` is asked to resume that one (reput/reget) so the bytes that already arrived stay.
    private static func runCopies(host: String, setup: [String], files: [FileCopy],
                                  command: (FileCopy, _ resume: Bool) throws -> String, progress: TransferProgress) throws {
        guard !files.isEmpty || !setup.isEmpty else { return }
        var next = 0         // the first file that is not complete yet
        var inFlight = false // files[next] has begun: it may be partly at its target
        while true {
            try progress.waitWhilePaused()
            var resume = false
            if inFlight {
                // What was interrupted is judged by what is there, not by what sftp reported. Resuming
                // appends to the partial file whatever it holds, so that is only safe while the source
                // is still the file that was inventoried; otherwise the file starts over.
                let file = files[next], arrived = arrivedSize(of: file)
                if let arrived, arrived <= file.size, file.resumable,
                   file.isSource((try? Transfers.item(at: file.from)) ?? nil) {
                    if arrived == file.size {
                        progress.finish()
                        inFlight = false
                        next += 1
                        if next == files.count { return }
                    } else {
                        resume = arrived > 0
                    }
                }
            }
            let first = next, begun = inFlight
            let lead = begun ? [] : setup
            let commands = try lead + files[first...].enumerated().map { try command($1, resume && $0 == 0) }
            let interrupts = progress.interruptCount
            do {
                try run(host, commands, progress: progress) { index in
                    let file = index - lead.count + first
                    guard file >= first, !(begun && file == first) else { return }
                    if inFlight { progress.finish() }
                    progress.begin(files[file].to.lastPathComponent, target: files[file].to, size: files[file].size)
                    next = file
                    inFlight = true
                }
                // A run that was interrupted is not trusted even if sftp reported success: check again.
                if progress.interruptCount == interrupts { break }
            } catch {
                // Losing the connection mid-transfer is not an error: wait to be resumed.
                if inFlight, !progress.isCancelled, (error as? SFTPError)?.isConnectionFailure == true {
                    progress.interrupt(error.localizedDescription)
                }
                guard progress.isCancelled || progress.isPaused || progress.interruptCount != interrupts else { throw error }
            }
            try progress.checkCancelled() // a terminated sftp reports a cancel, not an error
        }
        if inFlight { progress.finish() }
    }

    /// How much of `file` is at its target already; nil when nothing is, or when that cannot be told.
    private static func arrivedSize(of file: FileCopy) -> Int64? {
        file.to.isRemote
            ? (try? SFTP.size(of: file.to)) ?? nil
            : (try? FileManager.default.attributesOfItem(atPath: file.to.path))?[.size] as? Int64
    }

    /// Servers with OpenSSH's posix-rename replace an existing `target` silently. `replacing: false` asks for
    /// the plain SFTP rename ("rename -l"), which fails instead.
    public static func rename(_ source: URL, to target: URL, replacing: Bool = true) throws {
        try run(source.host!, [renameCommand(source, to: target, replacing: replacing)])
    }

    private static func renameCommand(_ source: URL, to target: URL, replacing: Bool) throws -> String {
        "rename \(replacing ? "" : "-l ")\(try quote(source.remotePath)) \(try quote(target.remotePath))"
    }

    /// Creates `url` and any missing parents.
    public static func makeDirectory(_ url: URL) throws {
        var commands: [String] = []
        var path = ""
        for part in url.remotePath.split(separator: "/") {
            path += "/" + part
            commands.append("-mkdir \(try quote(path))") // "-" prefix: ignore "already exists"
        }
        commands.append("cd \(try quote(url.remotePath))") // fails if the folder still isn't there
        try run(url.host!, commands)
    }

    /// Creates an empty file at `url`, and any missing parents, unless something is there already: an
    /// existing file stays as it is. Returns whether the file was created. The empty file is sent under
    /// another name and renamed without replacing, so a file that turns up meanwhile is not overwritten.
    public static func makeFile(_ url: URL) throws -> Bool {
        try makeFile(url, beforeSending: {})
    }

    /// `beforeSending` is for tests: it runs after the look at `url`, before the file is sent.
    static func makeFile(_ url: URL, beforeSending: () throws -> Void) throws -> Bool {
        if let existing = try item(at: url) {
            if existing.isDirectory { throw SFTPError(message: "\(url.displayPath) is a folder.") }
            return false
        }
        let parent = url.parentDirectory ?? url
        try makeDirectory(parent)
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("tc-new-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: empty.path, contents: nil) else {
            throw SFTPError(message: "Cannot write to \(empty.deletingLastPathComponent().path).")
        }
        defer { try? FileManager.default.removeItem(at: empty) }
        let sent = parent.child(".tc-new-\(UUID().uuidString)")
        try beforeSending()
        do {
            // The file gets the permissions of a new file on this Mac (`put` sends them, less what the
            // umask of the machine takes away).
            try run(url.host!, ["put \(quote(empty.path)) \(quote(sent.remotePath))",
                                renameCommand(sent, to: url, replacing: false)])
        } catch {
            do {
                try run(url.host!, ["rm \(quote(sent.remotePath))"])
            } catch let cleanup as SFTPError where cleanup.isConnectionFailure {
                // The machine is gone, so the file under the other name may still be there: say where.
                throw SFTPError(message: "\(error.localizedDescription)\n\n"
                                    + "An empty file may be left there as \(sent.displayPath).", isConnectionFailure: true)
            } catch {} // not there: it was never sent, or it has been renamed after all
            if let existing = try? item(at: url), !existing.isDirectory { return false } // it turned up meanwhile
            throw error
        }
        return true
    }

    /// Deletes permanently (SFTP has no Trash). Folders are emptied recursively first.
    public static func remove(_ url: URL, isDirectory: Bool) throws {
        guard isDirectory else {
            try run(url.host!, ["rm \(quote(url.remotePath))"])
            return
        }
        let children = try list(url, showHidden: true).filter { !$0.isParentLink }
        for child in children where child.isDirectory {
            try remove(child.url, isDirectory: true)
        }
        let files = try children.filter { !$0.isDirectory }.map { "rm \(try quote($0.url.remotePath))" }
        try run(url.host!, files + ["rmdir \(quote(url.remotePath))"])
    }
}

/// Parses `ls -lan` output from the OpenSSH sftp client, which formats every server the same way:
/// `drwxr-xr-x    5 1000     1000         4096 Dec  5 22:56 name`
public enum SFTPListing {
    /// `listed`: the remote folders the output is the listing of. A row is then only taken when it lies
    /// directly in one of them: a file name with a line break in it reads as rows of its own, which
    /// could name any path on the machine.
    public static func parse(_ output: String, in directory: URL, listed: [URL]? = nil, now: Date = Date()) -> [FileItem] {
        let folders = listed.map { Set($0.map { Location.normalize($0.remotePath) }) }
        var dates = DateParser(now: now)
        var items: [FileItem] = []
        for line in output.split(separator: "\n") {
            if let item = parseLine(line, in: directory, folders: folders, dates: &dates) {
                items.append(item)
            }
        }
        return items
    }

    static func parseLine(_ line: String, in directory: URL, folders: Set<String>? = nil, now: Date) -> FileItem? {
        var dates = DateParser(now: now)
        return parseLine(line[...], in: directory, folders: folders, dates: &dates)
    }

    private static func parseLine(_ line: Substring, in directory: URL, folders: Set<String>?,
                                  dates: inout DateParser) -> FileItem? {
        let utf8 = line.utf8
        var i = utf8.startIndex
        let end = utf8.endIndex
        guard i < end else { return nil }

        // Column 1: permissions starting with one of -dlcbps
        let typeByte = utf8[i]
        guard typeByte == 0x2D || typeByte == 0x64 || typeByte == 0x6C || typeByte == 0x63
                || typeByte == 0x62 || typeByte == 0x70 || typeByte == 0x73 else { return nil }
        guard skipToken(&i, end, utf8), skipSpaces(&i, end, utf8),
              skipToken(&i, end, utf8), skipSpaces(&i, end, utf8), // links
              skipToken(&i, end, utf8), skipSpaces(&i, end, utf8), // owner
              skipToken(&i, end, utf8), skipSpaces(&i, end, utf8)  // group
        else { return nil }

        // Column 5: size (\d+)
        guard let size = parseInt64(&i, end, utf8), skipSpaces(&i, end, utf8) else { return nil }

        // Column 6: month ([A-Za-z]{3}). A server that doesn't list in English ("Dez", "ene") still
        // lists the file: only its date is left out.
        let monthStart = i
        guard skipToken(&i, end, utf8), utf8.distance(from: monthStart, to: i) == 3,
              isMonthToken(utf8, from: monthStart),
              skipSpaces(&i, end, utf8) else { return nil }
        let month = monthNumber(utf8, from: monthStart)

        // Column 7: day (\d{1,2})
        let dayStart = i
        guard let day = parseSmallInt(&i, end, utf8, maxDigits: 2), i != dayStart,
              skipSpaces(&i, end, utf8) else { return nil }

        // Column 8: timeOrYear (\d{1,2}:\d{2} or \d{4})
        let timeStart = i
        guard skipToken(&i, end, utf8) else { return nil }
        let timeEnd = i
        guard let parsedTime = parseTimeOrYear(utf8, from: timeStart, to: timeEnd) else { return nil }

        // Single literal space followed by non-empty path
        guard i < end, utf8[i] == 0x20 else { return nil }
        i = utf8.index(after: i)
        guard i < end else { return nil }

        let isLink = typeByte == 0x6C // 'l'
        let isDirectory = typeByte == 0x64 // 'd'
        var path = line[i...]
        if isLink, let arrow = path.range(of: " -> ") { path = path[..<arrow.lowerBound] }

        let (parentPath, nameSub) = splitParentAndName(path)
        guard nameSub != ".", nameSub != ".." else { return nil }
        // No names with control characters, as in an archive's listing.
        guard !nameSub.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        if let folders, !folders.contains(Location.normalize(String(parentPath))) { return nil }

        let name = String(nameSub)
        let url = path.utf8.first == UInt8(ascii: "/") && directory.isRemote
            ? URL.remote(host: directory.host!, path: Location.normalize(String(path)))
            : directory.child(name)
        let modified = month.flatMap { dates.date(month: $0, day: day, timeOrYear: parsedTime) }
        return FileItem(
            url: url,
            name: name,
            isDirectory: isDirectory,
            isHidden: nameSub.utf8.first == UInt8(ascii: "."),
            size: size,
            modified: modified,
            isSymlink: isLink,
            isDateOnly: parsedTime.isYear)
    }

    // MARK: - Fast UTF-8 scanning helpers (shared with ArchiveListing)

    enum TimeOrYear {
        case time(hour: Int, minute: Int)
        case year(Int)

        var isYear: Bool {
            if case .year = self { return true }
            return false
        }
    }

    @inline(__always)
    static func isSpace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0D || b == 0x0B || b == 0x0C
    }

    @inline(__always)
    static func skipSpaces(_ i: inout Substring.UTF8View.Index, _ end: Substring.UTF8View.Index,
                           _ utf8: Substring.UTF8View) -> Bool {
        let start = i
        while i < end, isSpace(utf8[i]) { i = utf8.index(after: i) }
        return i != start
    }

    @inline(__always)
    static func skipToken(_ i: inout Substring.UTF8View.Index, _ end: Substring.UTF8View.Index,
                          _ utf8: Substring.UTF8View) -> Bool {
        let start = i
        while i < end, !isSpace(utf8[i]) { i = utf8.index(after: i) }
        return i != start
    }

    @inline(__always)
    static func skipDigits(_ i: inout Substring.UTF8View.Index, _ end: Substring.UTF8View.Index,
                           _ utf8: Substring.UTF8View) -> Bool {
        let start = i
        while i < end, utf8[i] >= 0x30, utf8[i] <= 0x39 { i = utf8.index(after: i) }
        return i != start && (i == end || isSpace(utf8[i]))
    }

    @inline(__always)
    static func parseInt64(_ i: inout Substring.UTF8View.Index, _ end: Substring.UTF8View.Index,
                           _ utf8: Substring.UTF8View) -> Int64? {
        let start = i
        var value: Int64 = 0
        var overflowed = false
        while i < end, utf8[i] >= 0x30, utf8[i] <= 0x39 {
            let digit = Int64(utf8[i] - 0x30)
            let (m, o1) = value.multipliedReportingOverflow(by: 10)
            let (a, o2) = m.addingReportingOverflow(digit)
            if o1 || o2 { overflowed = true } else { value = a }
            i = utf8.index(after: i)
        }
        guard i != start, i == end || isSpace(utf8[i]) else { return nil }
        return overflowed ? 0 : value
    }

    @inline(__always)
    static func parseSmallInt(_ i: inout Substring.UTF8View.Index, _ end: Substring.UTF8View.Index,
                              _ utf8: Substring.UTF8View, maxDigits: Int) -> Int? {
        var value = 0, digits = 0
        while i < end, utf8[i] >= 0x30, utf8[i] <= 0x39 {
            digits += 1
            if digits > maxDigits { return nil }
            value = value * 10 + Int(utf8[i] - 0x30)
            i = utf8.index(after: i)
        }
        guard digits > 0, i == end || isSpace(utf8[i]) else { return nil }
        return value
    }

    @inline(__always)
    /// Whether the three bytes at `start` are ASCII letters, the shape of a month column in any language.
    static func isMonthToken(_ utf8: Substring.UTF8View, from start: Substring.UTF8View.Index) -> Bool {
        var i = start
        for _ in 0..<3 {
            let b = utf8[i] | 0x20 // lowercase
            guard b >= 0x61 && b <= 0x7A else { return false }
            i = utf8.index(after: i)
        }
        return true
    }

    static func monthNumber(_ utf8: Substring.UTF8View, from start: Substring.UTF8View.Index) -> Int? {
        let i1 = utf8.index(after: start)
        let i2 = utf8.index(after: i1)
        let packed = (UInt32(utf8[start]) << 16) | (UInt32(utf8[i1]) << 8) | UInt32(utf8[i2])
        switch packed {
        case 0x4A616E: return 1  // Jan
        case 0x466562: return 2  // Feb
        case 0x4D6172: return 3  // Mar
        case 0x417072: return 4  // Apr
        case 0x4D6179: return 5  // May
        case 0x4A756E: return 6  // Jun
        case 0x4A756C: return 7  // Jul
        case 0x417567: return 8  // Aug
        case 0x536570: return 9  // Sep
        case 0x4F6374: return 10 // Oct
        case 0x4E6F76: return 11 // Nov
        case 0x446563: return 12 // Dec
        default: return nil
        }
    }

    @inline(__always)
    static func parseTimeOrYear(_ utf8: Substring.UTF8View, from start: Substring.UTF8View.Index,
                                to end: Substring.UTF8View.Index) -> TimeOrYear? {
        let len = utf8.distance(from: start, to: end)
        guard len == 4 || len == 5 else { return nil }
        var i = start, first = 0, digits = 0
        while i < end, utf8[i] >= 0x30, utf8[i] <= 0x39 {
            first = first * 10 + Int(utf8[i] - 0x30)
            digits += 1
            i = utf8.index(after: i)
        }
        if i == end {
            return digits == 4 ? .year(first) : nil
        }
        guard (digits == 1 || digits == 2), utf8[i] == 0x3A else { return nil }
        i = utf8.index(after: i)
        guard utf8.distance(from: i, to: end) == 2 else { return nil }
        let m1 = utf8[i], m2 = utf8[utf8.index(after: i)]
        guard m1 >= 0x30, m1 <= 0x39, m2 >= 0x30, m2 <= 0x39 else { return nil }
        return .time(hour: first, minute: Int(m1 - 0x30) * 10 + Int(m2 - 0x30))
    }

    /// Matches `(path as NSString).deletingLastPathComponent` and `.lastPathComponent` without Obj-C bridging.
    @inline(__always)
    private static func splitParentAndName(_ path: Substring) -> (parent: Substring, name: Substring) {
        let utf8 = path.utf8
        var end = utf8.endIndex
        while end > utf8.startIndex, utf8[utf8.index(before: end)] == 0x2F {
            end = utf8.index(before: end)
        }
        if end == utf8.startIndex { return (path.isEmpty ? "" : "/", path.isEmpty ? "" : "/") }
        let trimmed = path[..<end]
        guard let slash = trimmed.utf8.lastIndex(of: 0x2F) else { return ("", trimmed) }
        let name = trimmed[trimmed.utf8.index(after: slash)...]
        // Half-open: `...slash` would take the whole Character, a combining mark after the "/" with it.
        let parent = slash == trimmed.utf8.startIndex ? trimmed[..<trimmed.utf8.index(after: slash)] : trimmed[..<slash]
        return (parent, name)
    }

    /// Caches `Calendar.current`, current year, and already-resolved `(month, day, time/year)` dates across a listing.
    struct DateParser {
        let calendar: Calendar
        let currentYear: Int
        let futureCutoff: Date
        let tarPastCutoff: Date
        private var cache: [UInt64: Date] = [:]

        init(now: Date) {
            calendar = Calendar.current
            currentYear = calendar.component(.year, from: now)
            futureCutoff = now.addingTimeInterval(86_400)
            tarPastCutoff = now.addingTimeInterval(-365 * 86_400 / 2)
        }

        mutating func date(month: Int, day: Int, timeOrYear: TimeOrYear, allowFutureHalfYear: Bool = false) -> Date? {
            let key: UInt64
            switch timeOrYear {
            case .year(let y):
                key = (1 << 60) | (UInt64(y & 0xFFFF) << 24) | (UInt64(month & 0xF) << 16) | UInt64(day & 0xFF)
            case .time(let h, let m):
                key = (UInt64(allowFutureHalfYear ? 1 : 0) << 59) | (UInt64(month & 0xF) << 24)
                    | (UInt64(day & 0xFF) << 16) | (UInt64(h & 0xFF) << 8) | UInt64(m & 0xFF)
            }
            if let cached = cache[key] { return cached }

            let resolved: Date?
            switch timeOrYear {
            case .year(let y):
                resolved = calendar.date(from: DateComponents(year: y, month: month, day: day))
            case .time(let h, let m):
                var c = DateComponents(year: currentYear, month: month, day: day, hour: h, minute: m)
                if let d = calendar.date(from: c) {
                    if d > futureCutoff {
                        c.year = currentYear - 1
                        resolved = calendar.date(from: c)
                    } else {
                        resolved = d
                    }
                } else {
                    resolved = nil
                }
            }
            var finalDate = resolved
            if allowFutureHalfYear, !timeOrYear.isYear, let d = finalDate, d < tarPastCutoff {
                finalDate = calendar.date(byAdding: .year, value: 1, to: d)
            }
            if let finalDate { cache[key] = finalDate }
            return finalDate
        }
    }

    /// "Dec  5 22:56" (within the last ~6 months, year implied) or "Jul 22  2024".
    static func date(month: String, day: String, timeOrYear: String, now: Date) -> Date? {
        let mSub = month[...]
        guard mSub.utf8.count == 3, let m = monthNumber(mSub.utf8, from: mSub.utf8.startIndex),
              let d = Int(day) else { return nil }
        let tSub = timeOrYear[...]
        guard let parsed = parseTimeOrYear(tSub.utf8, from: tSub.utf8.startIndex, to: tSub.utf8.endIndex) else { return nil }
        var parser = DateParser(now: now)
        return parser.date(month: m, day: d, timeOrYear: parsed)
    }
}
