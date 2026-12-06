import Foundation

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
    /// Unix socket paths must stay under 104 bytes, hence a short private folder in /tmp.
    static let controlDirectory: String = {
        let dir = "/tmp/tc-\(getuid())"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return dir
    }()

    static var sshOptions: [String] {
        [
            "-o", "BatchMode=yes",            // never prompt: there is no terminal to answer
            "-o", "ConnectTimeout=10",
            "-o", "ServerAliveInterval=15",
            "-o", "ControlMaster=auto",
            "-o", "ControlPath=\(controlDirectory)/%C",
            "-o", "ControlPersist=300",
        ]
    }

    /// Runs sftp batch commands against `host` and returns stdout.
    /// `onCommand` is called as each command starts (sftp echoes "sftp> <command>" in batch mode).
    @discardableResult
    /// Cancelling `progress` terminates the sftp process; pausing it interrupts the running command,
    /// which lets sftp leave a clean partial file behind.
    static func run(_ host: String, _ commands: [String], progress: TransferProgress? = nil,
                    onCommand: ((Int) -> Void)? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sftp")
        process.arguments = ["-q", "-b", "-"] + sshOptions + [host]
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
        progress?.onInterrupt { cancelled in cancelled ? process.terminate() : process.interrupt() }
        defer { progress?.onInterrupt(nil) }
        input.fileHandleForWriting.write(commands.joined(separator: "\n").data(using: .utf8)! + Data("\n".utf8))
        try? input.fileHandleForWriting.close()
        var out = Data()
        var pending = Data()
        var started = 0
        while case let chunk = output.fileHandleForReading.availableData, !chunk.isEmpty {
            out.append(chunk)
            guard let onCommand else { continue }
            pending.append(chunk)
            while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                if pending[pending.startIndex..<newline].starts(with: Data("sftp> ".utf8)) {
                    onCommand(started)
                    started += 1
                }
                pending.removeSubrange(pending.startIndex...newline)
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

    /// Quotes a path for an sftp batch command.
    static func quote(_ path: String) -> String {
        "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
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
        var items = SFTPListing.parse(out, in: directory).filter { showHidden || !$0.isHidden }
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
            let out = try run(root.host!, level.map { "ls -lan \(quote($0.remotePath))" })
            let items = SFTPListing.parse(out, in: root)
            result += items
            level = items.filter(\.isDirectory).map(\.url)
        }
        return result
    }

    /// Current size of a (possibly still growing) remote file.
    static func size(of url: URL) throws -> Int64? {
        let out = try run(url.host!, ["ls -lan \(quote(url.remotePath))"])
        return SFTPListing.parse(out, in: url.parentDirectory ?? url).first?.size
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
        do {
            try run(url.host!, ["cd \(quote(url.remotePath))"])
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
    static func upload(_ files: [FileCopy], creating directories: [URL], host: String, progress: TransferProgress) throws {
        try runCopies(host: host, setup: directories.map { "-mkdir \(quote($0.remotePath))" }, files: files,
                      command: { "\($1 ? "reput" : "put") -p \(quote($0.from.path)) \(quote($0.to.remotePath))" },
                      progress: progress)
    }

    /// Downloads remote files (target folders must exist), all in one session.
    static func download(_ files: [FileCopy], host: String, progress: TransferProgress) throws {
        try runCopies(host: host, setup: [], files: files,
                      command: { "\($1 ? "reget" : "get") -p \(quote($0.from.remotePath)) \(quote($0.to.path))" },
                      progress: progress)
    }

    /// Runs one put/get per file in a single batch; sftp's command echo marks when each file starts.
    /// After a pause or a lost connection the batch starts again at the file that was in flight, and
    /// `command` is asked to resume that one (reput/reget) so the bytes that already arrived stay.
    private static func runCopies(host: String, setup: [String], files: [FileCopy],
                                  command: (FileCopy, _ resume: Bool) -> String, progress: TransferProgress) throws {
        guard !files.isEmpty || !setup.isEmpty else { return }
        var next = 0         // the first file that is not complete yet
        var inFlight = false // files[next] has begun: it may be partly at its target
        while true {
            try progress.waitWhilePaused()
            var resume = false
            if inFlight {
                let file = files[next], partial = arrivedSize(of: file)
                if file.size > 0, partial >= file.size {
                    // It was stopped just after its last byte: sftp refuses to resume a complete file.
                    progress.finish()
                    inFlight = false
                    next += 1
                    if next == files.count { return }
                } else {
                    resume = partial > 0
                }
            }
            let first = next, begun = inFlight
            let lead = begun ? [] : setup
            let commands = lead + files[first...].enumerated().map { command($1, resume && $0 == 0) }
            do {
                try run(host, commands, progress: progress) { index in
                    let file = index - lead.count + first
                    guard file >= first, !(begun && file == first) else { return }
                    if inFlight { progress.finish() }
                    progress.begin(files[file].to.lastPathComponent, target: files[file].to, size: files[file].size)
                    next = file
                    inFlight = true
                }
                break
            } catch {
                try progress.checkCancelled() // a terminated sftp reports a cancel, not an error
                // Losing the connection mid-transfer is not an error either: wait to be resumed.
                if inFlight, (error as? SFTPError)?.isConnectionFailure == true {
                    progress.interrupt(error.localizedDescription)
                }
                guard progress.isPaused else { throw error }
            }
        }
        if inFlight { progress.finish() }
    }

    /// How much of `file` is at its target already (0 when nothing is, or when that cannot be told).
    private static func arrivedSize(of file: FileCopy) -> Int64 {
        let bytes = file.to.isRemote
            ? (try? SFTP.size(of: file.to)) ?? nil
            : (try? FileManager.default.attributesOfItem(atPath: file.to.path))?[.size] as? Int64
        return bytes ?? 0
    }

    /// Servers with OpenSSH's posix-rename replace an existing `target` silently. `replacing: false` asks for
    /// the plain SFTP rename ("rename -l"), which fails instead.
    public static func rename(_ source: URL, to target: URL, replacing: Bool = true) throws {
        try run(source.host!, ["rename \(replacing ? "" : "-l ")\(quote(source.remotePath)) \(quote(target.remotePath))"])
    }

    /// Creates `url` and any missing parents.
    public static func makeDirectory(_ url: URL) throws {
        var commands: [String] = []
        var path = ""
        for part in url.remotePath.split(separator: "/") {
            path += "/" + part
            commands.append("-mkdir \(quote(path))") // "-" prefix: ignore "already exists"
        }
        commands.append("cd \(quote(url.remotePath))") // fails if the folder still isn't there
        try run(url.host!, commands)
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
        let files = children.filter { !$0.isDirectory }.map { "rm \(quote($0.url.remotePath))" }
        try run(url.host!, files + ["rmdir \(quote(url.remotePath))"])
    }
}

/// Parses `ls -lan` output from the OpenSSH sftp client, which formats every server the same way:
/// `drwxr-xr-x    5 1000     1000         4096 Dec  5 22:56 name`
public enum SFTPListing {
    public static func parse(_ output: String, in directory: URL, now: Date = Date()) -> [FileItem] {
        output.split(separator: "\n").compactMap { parseLine(String($0), in: directory, now: now) }
    }

    static func parseLine(_ line: String, in directory: URL, now: Date) -> FileItem? {
        guard let m = line.firstMatch(
            of: /^([\-dlcbps][^\s]*)\s+\S+\s+\S+\s+\S+\s+(\d+)\s+([A-Za-z]{3})\s+(\d{1,2})\s+(\d{1,2}:\d{2}|\d{4}) (.+)$/
        ) else { return nil }
        let perms = m.1
        let isLink = perms.hasPrefix("l")
        var path = String(m.6)
        if isLink, let arrow = path.range(of: " -> ") { path = String(path[..<arrow.lowerBound]) }
        // `ls <dir>` prints each entry as "<dir>/<name>"; batched listings of several folders rely on that.
        let name = (path as NSString).lastPathComponent
        guard name != ".", name != ".." else { return nil }
        let url = path.hasPrefix("/") && directory.isRemote
            ? URL.remote(host: directory.host!, path: Location.normalize(path))
            : directory.child(name)
        return FileItem(
            url: url,
            name: name,
            isDirectory: perms.hasPrefix("d"),
            isHidden: name.hasPrefix("."),
            size: Int64(m.2) ?? 0,
            modified: date(month: String(m.3), day: String(m.4), timeOrYear: String(m.5), now: now),
            isSymlink: isLink)
    }

    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// "Dec  5 22:56" (within the last ~6 months, year implied) or "Jul 22  2024".
    static func date(month: String, day: String, timeOrYear: String, now: Date) -> Date? {
        guard let monthIndex = months.firstIndex(of: month), let day = Int(day) else { return nil }
        let calendar = Calendar.current
        var c = DateComponents(month: monthIndex + 1, day: day)
        if timeOrYear.contains(":") {
            let hm = timeOrYear.split(separator: ":").compactMap { Int($0) }
            c.hour = hm[0]; c.minute = hm[1]
            c.year = calendar.component(.year, from: now)
            if let d = calendar.date(from: c), d > now.addingTimeInterval(86_400) { c.year! -= 1 }
        } else {
            c.year = Int(timeOrYear)
        }
        return calendar.date(from: c)
    }
}
