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
    @discardableResult
    static func run(_ host: String, _ commands: [String]) throws -> String {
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
        input.fileHandleForWriting.write(commands.joined(separator: "\n").data(using: .utf8)! + Data("\n".utf8))
        try? input.fileHandleForWriting.close()
        let out = output.fileHandleForReading.readDataToEndOfFile()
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

    /// Copies a local file or folder to `target`, which must not exist yet.
    public static func upload(_ local: URL, to target: URL) throws {
        try run(target.host!, ["put -r -p \(quote(local.path)) \(quote(target.remotePath))"])
    }

    /// Copies a remote file or folder to the local `target`, which must not exist yet.
    public static func download(_ source: URL, to target: URL) throws {
        try run(source.host!, ["get -r -p \(quote(source.remotePath)) \(quote(target.path))"])
    }

    public static func rename(_ source: URL, to target: URL) throws {
        try run(source.host!, ["rename \(quote(source.remotePath)) \(quote(target.remotePath))"])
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
        var name = String(m.6)
        if isLink, let arrow = name.range(of: " -> ") { name = String(name[..<arrow.lowerBound]) }
        // `ls <dir>` prints each entry as "<dir>/<name>".
        name = (name as NSString).lastPathComponent
        guard name != ".", name != ".." else { return nil }
        return FileItem(
            url: directory.child(name),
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
