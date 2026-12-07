import Foundation
import os

/// Finds files below a folder by name and, optionally, by the text they contain. The same `find` and
/// `grep` command line does the work on this Mac and, over the system `ssh`, on a remote machine.
public struct FileSearch: Sendable {
    /// The folder to search, with everything below it; local or remote.
    public var root: URL
    /// A `NamePattern` like the quick filter's: `*.txt;report*`, or plain text that may occur anywhere
    /// in the name. Empty: every name.
    public var name: String
    /// Text the file must contain, case ignored. Empty: the name alone decides, and folders are found too.
    public var text: String
    /// Without it, names starting with a dot are left out, and folders so named are not looked into.
    public var includeHidden: Bool

    public init(root: URL, name: String, text: String = "", includeHidden: Bool = false) {
        self.root = root
        self.name = name
        self.text = text
        self.includeHidden = includeHidden
    }

    /// The command line, to be run in the folder to search. It prints each path it finds as "./sub/name"
    /// followed by a NUL byte. Every word that comes from the user is quoted with `Shell.quote`, and the
    /// rest is spelled so that sh, bash, zsh and fish read it alike, with GNU, BSD and BusyBox `find`.
    var command: String {
        var words = ["command", "find", "."]
        if !includeHidden { words += ["-name", Shell.quote(".?*"), "-prune", "-o"] }
        let names = NamePattern(name, containing: true).patterns.map { "-iname \(Shell.quote(Self.findPattern($0)))" }
        if !names.isEmpty { words += ["\\(", names.joined(separator: " -o "), "\\)"] }
        if text.isEmpty {
            words.append("-print0")
        } else {
            // grep names the files that contain the text, each followed by a NUL byte (--null), and keeps
            // quiet about the ones it may not read (-s). The text is taken literally (-F), case ignored.
            words += ["-type", "f", "-exec", "grep", "-l", "-i", "-F", "-s", "--null", "-e", Shell.quote(text),
                      Shell.quote("{}"), "+"]
        }
        return words.joined(separator: " ")
    }

    /// A `NamePattern` glob as `find` reads it: there `[` and `\` are special too, here they are not.
    static func findPattern(_ glob: String) -> String {
        var result = ""
        for character in glob {
            if character == "[" || character == "\\" { result += "\\" }
            result.append(character)
        }
        return result
    }

    /// Runs the search and waits for it. Blocks: call it off the main thread. `found` gets the files as
    /// they turn up, in batches. Cancelling `progress` terminates the search; what was found until then stays.
    /// Returns what `find` and `grep` complained about (folders that may not be read, a folder that is gone).
    /// Throws when the search can't be started or the remote machine can't be reached.
    @discardableResult
    public func run(progress: TransferProgress? = nil, found: ([URL]) -> Void) throws -> String {
        let process = Process()
        if root.isRemote {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = SFTP.sshOptions + ["--", root.host!, Shell.remoteCommand(command, in: root.remotePath)]
        } else {
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", command]
            process.currentDirectoryURL = root
        }
        let output = Pipe(), errors = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        // The complaints are read as they come, so that they can't fill their pipe and hold up the search;
        // only the first few are kept.
        let complaints = OSAllocatedUnfairLock(initialState: Data())
        errors.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            complaints.withLock { if $0.count < 2000 { $0.append(data) } }
        }
        defer { errors.fileHandleForReading.readabilityHandler = nil }
        try process.run()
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
        // ssh reports its own failures with 255. A search that was cancelled just ends.
        if root.isRemote, process.terminationStatus == 255, progress?.isCancelled != true {
            throw SFTPError(message: "\(root.host!): \(said.isEmpty ? "connection failed" : said)", isConnectionFailure: true)
        }
        return said
    }

    /// The file a path printed by the search stands for.
    func url(for path: String) -> URL {
        root.isRemote ? .remote(host: root.host!, path: Location.normalize(root.remotePath + "/" + path))
                      : URL(fileURLWithPath: (root.path as NSString).appendingPathComponent(path))
    }

    // MARK: - Results as a listing

    /// The files of `found` that still exist, as a panel lists them ("feed to panel"): ".." first, which
    /// leads back to `root`, the folder that was searched, then folders and files sorted by `sort`.
    /// Each is named by its path below `root`. Blocks, for remote files with one sftp round trip.
    public static func list(_ found: [URL], in root: URL, sort: FileSortOrder = .default) throws -> [FileItem] {
        var items: [FileItem]
        if root.isRemote {
            let wanted = Set(found)
            let folders = Array(Set(found.compactMap(\.parentDirectory)))
            // "-": a folder that is gone by now doesn't end the batch.
            let out = folders.isEmpty ? "" : try SFTP.run(root.host!, try folders.map { "-ls -lan \(try SFTP.quote($0.remotePath))" })
            items = SFTPListing.parse(out, in: root, listed: folders).filter { wanted.contains($0.url) }
        } else {
            items = found.compactMap { url in
                guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
                return FileItem(url: url, name: url.lastPathComponent,
                                isDirectory: attributes[.type] as? FileAttributeType == .typeDirectory,
                                isHidden: url.lastPathComponent.hasPrefix("."),
                                size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                                modified: attributes[.modificationDate] as? Date)
            }
        }
        let prefix = root.remotePath.hasSuffix("/") ? root.remotePath : root.remotePath + "/"
        items = items.map { item in
            let path = item.url.remotePath
            return FileItem(url: item.url, name: path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : item.name,
                            isDirectory: item.isDirectory, isHidden: item.isHidden, size: item.size,
                            modified: item.modified, isSymlink: item.isSymlink, isDateOnly: item.isDateOnly)
        }
        return [FileItem(url: root, name: "..", isDirectory: true, isHidden: false, size: 0, modified: nil,
                         isParentLink: true)] + sort.sorted(items)
    }
}

/// Puts what a search prints (see `FileSearch.command`) back together into paths, in whatever pieces
/// it arrives. The names come from a disk, maybe on another machine, and are not to be trusted: a path
/// counts only when it is UTF-8, starts with "./", stays below the folder and has no control character
/// in it. Anything else is dropped.
struct SearchOutput {
    private var rest = Data()

    /// The paths that `chunk` completes, without their "./".
    mutating func take(_ chunk: Data) -> [String] {
        rest.append(chunk)
        var paths: [String] = []
        while let end = rest.firstIndex(of: 0) {
            let record = rest[rest.startIndex..<end]
            rest.removeSubrange(rest.startIndex...end)
            guard let text = String(data: record, encoding: .utf8), text.hasPrefix("./") else { continue }
            let path = String(text.dropFirst(2))
            guard !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
                  !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { ["", ".", ".."].contains($0) })
            else { continue }
            paths.append(path)
        }
        return paths
    }
}
