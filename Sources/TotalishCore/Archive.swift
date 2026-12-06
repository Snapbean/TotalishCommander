import Foundation
import os

/// Archives on this Mac, browsed like folders (`URL.archive`) and read with the system `tar` (bsdtar),
/// which lists and unpacks zip as well as tar and its compressed forms. An archive is listed from its
/// index, without unpacking it. Archives are read-only: files are copied out of them, and `pack` writes
/// a new one, but nothing is added to or changed in an existing archive.
/// All calls block (a compressed tar is read to its end to list it): run them off the main thread.
public enum Archive {
    /// The file names opened as archives; packing takes its format from the same endings.
    static let suffixes = [".zip", ".tar", ".tar.gz", ".tgz", ".tar.bz2", ".tbz", ".tbz2", ".tar.xz", ".txz", ".7z"]

    public static func isArchive(_ name: String) -> Bool {
        let name = name.lowercased()
        return suffixes.contains { name.hasSuffix($0) && name.count > $0.count }
    }

    // MARK: - Browsing

    /// Lists a folder inside an archive like `DirectoryLister`: ".." first (at the top level it leads
    /// back to the folder the archive is in), then directories, then files.
    public static func list(_ directory: URL, showHidden: Bool, sort: FileSortOrder = .default) throws -> [FileItem] {
        let file = directory.archiveFile, inner = directory.archivePath
        let entries = try index(of: file)
        guard inner.isEmpty || entries[inner]?.isDirectory == true else {
            throw SFTPError(message: "\(file.lastPathComponent) has no folder \(inner).")
        }
        let items = entries.values.filter { ($0.path as NSString).deletingLastPathComponent == inner }
            .map { item($0, in: file) }
            .filter { showHidden || !$0.isHidden }
        return [FileItem(url: directory.parentDirectory!, name: "..", isDirectory: true, isHidden: false,
                         size: 0, modified: nil, isParentLink: true)] + sort.sorted(items)
    }

    /// Everything below `root`, a folder inside an archive.
    static func listTree(_ root: URL) throws -> [FileItem] {
        let file = root.archiveFile, prefix = root.archivePath.isEmpty ? "" : root.archivePath + "/"
        return try index(of: file).values.filter { $0.path.hasPrefix(prefix) }.map { item($0, in: file) }
    }

    static func item(at url: URL) throws -> FileItem? {
        try index(of: url.archiveFile)[url.archivePath].map { item($0, in: url.archiveFile) }
    }

    private static func item(_ entry: ArchiveEntry, in file: URL) -> FileItem {
        let name = (entry.path as NSString).lastPathComponent
        return FileItem(url: .archive(file, path: entry.path), name: name, isDirectory: entry.isDirectory,
                        isHidden: name.hasPrefix("."), size: entry.size, modified: entry.modified,
                        isSymlink: entry.isSymlink, isDateOnly: entry.isDateOnly)
    }

    /// The indexes read last, by archive path, each with the size and date its file had: moving around
    /// in an archive must not read it again, a changed archive must be.
    private static let cache = OSAllocatedUnfairLock(initialState: [String: (stamp: String, entries: [String: ArchiveEntry])]())

    /// The entries of an archive by their path inside it.
    static func index(of file: URL) throws -> [String: ArchiveEntry] {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        let stamp = "\(attributes[.size] ?? 0) \(attributes[.modificationDate] ?? 0)"
        if let cached = cache.withLock({ $0[file.path] }), cached.stamp == stamp { return cached.entries }
        var listing = ""
        try tar(["-tvf", file.path]) { line, complete in
            if complete { listing += line + "\n" }
        }
        let entries = ArchiveListing.parse(listing)
        cache.withLock {
            if $0.count >= 4 { $0.removeAll() } // two panels: a handful is plenty
            $0[file.path] = (stamp, entries)
        }
        return entries
    }

    // MARK: - Unpacking

    /// Copies files out of one archive to their targets, which must not exist yet. tar unpacks into a
    /// hidden folder next to the first target, and each file is moved into place once it is complete:
    /// a cancelled copy leaves the finished files and nothing of the one in flight.
    static func extract(_ files: [FileCopy], progress: TransferProgress) throws {
        guard let first = files.first else { return }
        let fm = FileManager.default
        let entries = try index(of: first.from.archiveFile)
        let staging = first.to.deletingLastPathComponent().appendingPathComponent(".tc-extract-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        var pending: [String: FileCopy] = [:]
        var members = Data()
        for file in files {
            guard let entry = entries[file.from.archivePath] else {
                throw SFTPError(message: "\(file.from.lastPathComponent) is no longer in the archive.")
            }
            pending[entry.path] = file
            // tar takes the names as patterns: keep its special characters literal.
            members.append(Data(entry.member.replacing(/[\\*?\[^]/) { "\\" + $0.output }.utf8) + [0])
        }
        let list = staging.appendingPathComponent("members")
        let unpacked = staging.appendingPathComponent("unpacked")
        try members.write(to: list)
        try fm.createDirectory(at: unpacked, withIntermediateDirectories: true)

        // With -v, tar prints "x <name>" when it starts a file and ends the line when the file is complete.
        var current: String?
        try tar(["-xvf", first.from.archiveFile.path, "-C", unpacked.path, "--null", "-T", list.path],
                progress: progress) { line, complete in
            guard line.hasPrefix("x "), let path = ArchiveListing.normalized(ArchiveListing.unescape(String(line.dropFirst(2)))),
                  let file = pending[path] else { return }
            let staged = unpacked.appendingPathComponent(path)
            if current != path {
                current = path
                progress.begin(file.to.lastPathComponent, target: staged, size: file.size)
            }
            guard complete else { return }
            try fm.moveItem(at: staged, to: file.to)
            progress.finish()
            pending[path] = nil
            current = nil
        }
        if let missing = pending.values.first {
            throw SFTPError(message: "\(missing.from.lastPathComponent) could not be unpacked.")
        }
    }

    /// Unpacks a single file for viewing.
    public static func extract(_ source: URL, to target: URL) throws {
        try extract([FileCopy(from: source, to: target, size: 0, modified: nil)], progress: TransferProgress())
    }

    // MARK: - Packing

    /// Packs `sources`, entries of one local folder, into a new archive at `target`, whose name decides
    /// the format (`.zip`, `.tar.gz`, …). The archive is written under a hidden name next to the target
    /// and put in place when it is complete: a cancelled or failed pack leaves nothing behind, and an
    /// existing file at `target` is replaced (only with `replacing`) by a complete archive or not at all.
    public static func pack(_ sources: [URL], to target: URL, replacing: Bool = false,
                            progress: TransferProgress = TransferProgress()) -> [TransferError] {
        guard let folder = sources.first?.deletingLastPathComponent() else { return [] }
        let fm = FileManager.default
        let partial = target.deletingLastPathComponent()
            .appendingPathComponent(".tc-pack-\(UUID().uuidString)-\(target.lastPathComponent)")
        defer { try? fm.removeItem(at: partial) }
        do {
            if !replacing, fm.fileExists(atPath: target.path) { throw SFTPError(message: "Already exists.") }
            if sources.contains(where: { Transfers.path(target).hasPrefix(Transfers.path($0) + "/") }) {
                throw SFTPError(message: "Cannot pack a folder into itself.")
            }
            var sizes: [String: Int64] = [:]
            for source in sources {
                guard let item = try Transfers.item(at: source) else {
                    throw SFTPError(message: "\(source.lastPathComponent) no longer exists.")
                }
                for file in [item] + (item.isDirectory ? try Transfers.localTree(source) : []) where !file.isDirectory {
                    sizes[Transfers.path(file.url)] = file.size
                    progress.addTotal(file.size)
                }
            }
            // "./": tar would take a name starting with "-" or "@" for an option or an archive to merge.
            let names = sources.map(\.lastPathComponent).map { $0.hasPrefix("-") || $0.hasPrefix("@") ? "./" + $0 : $0 }
            var current: String?
            try tar(["-a", "-cvf", partial.path, "-C", folder.path, "--"] + names, progress: progress) { line, complete in
                guard line.hasPrefix("a ") else { return }
                let file = folder.appendingPathComponent(ArchiveListing.unescape(String(line.dropFirst(2))))
                guard let size = sizes[Transfers.path(file)] else { return }
                if current != file.path {
                    current = file.path
                    progress.begin(file.lastPathComponent, target: file, size: size)
                }
                guard complete else { return }
                progress.finish()
                current = nil
            }
            if replacing { try? fm.removeItem(at: target) }
            try fm.moveItem(at: partial, to: target)
            return []
        } catch is TransferCancelled {
            return []
        } catch {
            return [TransferError(source: target, message: error.localizedDescription)]
        }
    }

    // MARK: - tar

    /// Runs the system tar and hands over what it prints line by line, as it arrives: `complete` is
    /// false for a line tar has begun but not ended yet. Throws what tar complained about when it fails,
    /// or what `onLine` throws, which also stops tar. Pausing `progress` suspends tar, cancelling ends it.
    private static func tar(_ arguments: [String], progress: TransferProgress? = nil,
                            onLine: (_ line: String, _ complete: Bool) throws -> Void) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = arguments
        // Names as UTF-8 and dates like "Dec  6 10:00", whatever the user's language.
        process.environment = ["LC_ALL": "en_US.UTF-8"]
        let output = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let pid = process.processIdentifier
        progress?.onInterrupt {
            guard let progress, !progress.isCancelled else { return process.terminate() }
            kill(pid, SIGSTOP)
            DispatchQueue.global().async {
                try? progress.waitWhilePaused() // until resumed or cancelled
                kill(pid, SIGCONT)
            }
        }
        defer { progress?.onInterrupt(nil) }

        var pending = Data(), complaints: [String] = [], failure: Error?
        func handle(_ line: Data, _ complete: Bool) {
            let line = String(decoding: line, as: UTF8.self)
            if complete, line.hasPrefix("tar: ") { complaints.append(String(line.dropFirst(5))) }
            guard failure == nil else { return }
            do {
                try onLine(line, complete)
            } catch {
                failure = error
                process.terminate()
            }
        }
        while case let chunk = output.fileHandleForReading.availableData, !chunk.isEmpty {
            pending.append(chunk)
            while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                handle(pending[pending.startIndex..<newline], true)
                pending.removeSubrange(pending.startIndex...newline)
            }
            if !pending.isEmpty { handle(pending, false) }
        }
        process.waitUntilExit()
        try progress?.checkCancelled()
        if let failure { throw failure }
        guard process.terminationStatus == 0 else {
            throw SFTPError(message: complaints.isEmpty ? "tar failed (\(process.terminationStatus))."
                                                        : complaints.joined(separator: "\n"))
        }
    }
}

/// A file or folder in an archive.
struct ArchiveEntry: Equatable, Sendable {
    /// Where it is shown: "docs/a.txt", without "./" or a trailing slash.
    let path: String
    /// Its name as the archive has it ("./docs/a.txt"), which is what tar unpacks it by.
    let member: String
    let isDirectory: Bool
    let size: Int64
    let modified: Date?
    var isSymlink = false
    var isDateOnly = false
}

/// Parses `tar -tv` output (bsdtar, for any archive format), which looks like `ls -l`:
/// `-rw-r--r--  0 mira   staff     123 Dec  6 10:00 docs/my file.txt`
enum ArchiveListing {
    /// The entries by path, with an entry for every folder on the way: archives often don't list their folders.
    static func parse(_ output: String, now: Date = Date()) -> [String: ArchiveEntry] {
        var entries: [String: ArchiveEntry] = [:]
        for line in output.split(separator: "\n") {
            guard let entry = parseLine(String(line), now: now) else { continue }
            entries[entry.path] = entry
            var folder = (entry.path as NSString).deletingLastPathComponent
            while !folder.isEmpty, entries[folder] == nil {
                entries[folder] = ArchiveEntry(path: folder, member: folder, isDirectory: true, size: 0, modified: nil)
                folder = (folder as NSString).deletingLastPathComponent
            }
        }
        return entries
    }

    static func parseLine(_ line: String, now: Date) -> ArchiveEntry? {
        // Owner and group may be names with spaces or numbers: the size is the number before the date.
        guard let m = line.firstMatch(
            of: /^([\-a-zA-Z])\S*\s+\d+\s+.*?\s(\d+)\s+([A-Z][a-z]{2})\s+(\d{1,2})\s+(\d{1,2}:\d{2}|\d{4}) (.+)$/
        ) else { return nil }
        var name = String(m.6)
        let isLink = m.1 == "l"
        if isLink, let arrow = name.range(of: " -> ") { name = String(name[..<arrow.lowerBound]) }
        if m.1 == "h", let link = name.range(of: " link to ") { name = String(name[..<link.lowerBound]) }
        name = unescape(name)
        guard let path = normalized(name) else { return nil }
        return ArchiveEntry(
            path: path,
            member: name.hasSuffix("/") ? String(name.dropLast()) : name,
            isDirectory: m.1 == "d",
            size: Int64(m.2) ?? 0,
            modified: SFTPListing.date(month: String(m.3), day: String(m.4), timeOrYear: String(m.5), now: now),
            isSymlink: isLink,
            isDateOnly: !m.5.contains(":"))
    }

    /// The path a member name stands for: no "./", no leading or trailing slash. Nil for the archive's
    /// own top level ("./") and for names that would lead out of the archive ("../x").
    static func normalized(_ member: String) -> String? {
        let parts = member.split(separator: "/").filter { $0 != "." }
        guard !parts.isEmpty, !parts.contains("..") else { return nil }
        return parts.joined(separator: "/")
    }

    /// tar prints a backslash as `\\`, control characters as `\n`, `\t`, … and bytes that are not text as `\303`.
    static func unescape(_ text: String) -> String {
        guard text.contains("\\") else { return text }
        let letters: [UInt8: UInt8] = [0x61: 7, 0x62: 8, 0x66: 12, 0x6E: 10, 0x72: 13, 0x74: 9, 0x76: 11, 0x5C: 0x5C]
        let bytes = Array(text.utf8)
        var result: [UInt8] = []
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x5C, i + 1 < bytes.count {
                if let letter = letters[bytes[i + 1]] {
                    result.append(letter)
                    i += 2
                    continue
                }
                if i + 3 < bytes.count, let byte = UInt8(String(decoding: bytes[i + 1...i + 3], as: UTF8.self), radix: 8) {
                    result.append(byte)
                    i += 4
                    continue
                }
            }
            result.append(bytes[i])
            i += 1
        }
        return String(decoding: result, as: UTF8.self)
    }
}
