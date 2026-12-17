import Foundation
import os

/// Archives on this Mac, browsed like folders (`URL.archive`) and read with the system `tar` (bsdtar),
/// which lists and unpacks zip as well as tar and its compressed forms. An archive is listed from its
/// index, without unpacking it. Files are copied out of any archive, and `pack` writes a new zip. Only a
/// zip is changed, with the system `zip`: files and folders are added to it and deleted from it. The
/// changed archive is written next to the original and takes its place when it is complete.
/// All calls block (a compressed tar is read to its end to list it): run them off the main thread.
public enum Archive {
    /// The file names opened as archives.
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
        let idx = try archiveIndex(of: file)
        guard inner.isEmpty || idx.entries[inner]?.isDirectory == true else {
            throw SFTPError(message: "\(file.lastPathComponent) has no folder \(inner).")
        }
        let children = idx.byFolder[inner] ?? []
        var items: [FileItem] = []
        items.reserveCapacity(children.count)
        for entry in children {
            let fileItem = item(entry, in: file)
            if showHidden || !fileItem.isHidden { items.append(fileItem) }
        }
        return [FileItem(url: directory.parentDirectory!, name: "..", isDirectory: true, isHidden: false,
                         size: 0, modified: nil, isParentLink: true)] + sort.sorted(items)
    }

    /// Everything below `root`, a folder inside an archive.
    static func listTree(_ root: URL) throws -> [FileItem] {
        let file = root.archiveFile, prefix = root.archivePath.isEmpty ? "" : root.archivePath + "/"
        return try archiveIndex(of: file).entries.values.filter { $0.path.utf8.starts(with: prefix.utf8) }.map { item($0, in: file) }
    }

    static func item(at url: URL) throws -> FileItem? {
        try archiveIndex(of: url.archiveFile).entries[url.archivePath].map { item($0, in: url.archiveFile) }
    }

    private static func item(_ entry: ArchiveEntry, in file: URL) -> FileItem {
        let name = ArchiveListing.lastComponent(entry.path)
        return FileItem(url: .archive(file, path: entry.path), name: name, isDirectory: entry.isDirectory,
                        isHidden: name.hasPrefix("."), size: entry.size, modified: entry.modified,
                        isSymlink: entry.isSymlink, isDateOnly: entry.isDateOnly)
    }

    private struct ArchiveIndex: Sendable {
        let entries: [String: ArchiveEntry]
        /// Direct children keyed by parent folder path ("" for top-level entries).
        let byFolder: [String: [ArchiveEntry]]
    }

    /// The indexes read last, by archive path, each with the size and date its file had: moving around
    /// in an archive must not read it again, a changed archive must be.
    private static let cache = OSAllocatedUnfairLock(initialState: [String: (stamp: String, index: ArchiveIndex)]())

    /// The entries of an archive by their path inside it.
    static func index(of file: URL) throws -> [String: ArchiveEntry] {
        try archiveIndex(of: file).entries
    }

    /// Which file an archive is, its size and its date to the last digit: another stamp, another archive.
    /// Of the file itself, also when `file` is a link to it.
    private static func stamp(of file: URL) throws -> String {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.resolvingSymlinksInPath().path)
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(attributes[.systemFileNumber] ?? 0) \(attributes[.size] ?? 0) \(modified)"
    }

    private static func archiveIndex(of file: URL) throws -> ArchiveIndex {
        let stamp = try stamp(of: file)
        if let cached = cache.withLock({ $0[file.path] }), cached.stamp == stamp { return cached.index }
        var parser = ArchiveListing.Parser()
        // Owner and group as numbers: their names come from the archive and could imitate the columns after them.
        try tar(["-tvf", file.path, "--numeric-owner"]) { line, complete in
            if complete { parser.addLine(line[...]) }
        }
        let entries = parser.entries
        var byFolder: [String: [ArchiveEntry]] = [:]
        for entry in entries.values {
            byFolder[ArchiveListing.parentPath(entry.path), default: []].append(entry)
        }
        let idx = ArchiveIndex(entries: entries, byFolder: byFolder)
        cache.withLock {
            if $0.count >= 4 { $0.removeAll() } // two panels: a handful is plenty
            $0[file.path] = (stamp, idx)
        }
        return idx
    }

    // MARK: - Unpacking

    /// Test seam: how often each archive (by path) has been read through to unpack files.
    static let passes = OSAllocatedUnfairLock(initialState: [String: Int]())

    /// Copies files out of one archive to their targets, which must not exist yet, in one pass over the
    /// archive. tar unpacks into a hidden folder next to the first target, and each file is moved into
    /// place once it is complete: a cancelled copy leaves the finished files and nothing of the one in
    /// flight. Returns the files that could not be unpacked, each with tar's reason; the others are copied.
    /// A target in `replacing` holds a file that is to be overwritten: it is, by the complete new file.
    static func extract(_ files: [FileCopy], replacing: Set<URL> = [],
                        progress: TransferProgress) throws -> [TransferError] {
        guard let first = files.first else { return [] }
        let fm = FileManager.default
        let entries = try index(of: first.from.archiveFile)
        let staging = first.to.deletingLastPathComponent().appendingPathComponent(".tc-extract-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        var failed: [TransferError] = []
        var pending: [String: FileCopy] = [:]
        // Moved into place when tar is done rather than as they complete: tar needs the target of a hard
        // link where it unpacked it, and of a name the archive holds several times the last one counts.
        var held: Set<String> = []
        var members = Data()
        // tar takes the names as patterns: keep its special characters literal.
        func add(_ member: String) { members.append(Data(member.replacing(/[\\*?\[^$]/) { "\\" + $0.output }.utf8) + [0]) }
        // Two names the disk may take for one (a.txt and A.TXT) would be unpacked over each other.
        let sharing = Dictionary(files.map { ($0.from.archivePath.lowercased(), 1) }, uniquingKeysWith: +)
        for file in files {
            let path = file.from.archivePath
            var problem: String?
            if entries[path] == nil {
                problem = "Is no longer in the archive."
            } else if path.contains("\u{FFFD}") {
                problem = "Its name is not valid text (UTF-8), so it cannot be unpacked."
            } else if sharing[path.lowercased()]! > 1 {
                problem = "Another name differs from this one only in upper and lower case: copy them one at a time."
            }
            guard let entry = entries[path], problem == nil else {
                failed.append(TransferError(source: file.from, message: problem!))
                continue
            }
            pending[path] = file
            add(entry.member)
            if entry.isRepeated { held.insert(path) }
            if let target = entry.linkTarget, let targetPath = ArchiveListing.normalized(target) {
                add(target)
                held.insert(targetPath)
            }
        }
        guard !pending.isEmpty else { return failed }
        let list = staging.appendingPathComponent("members")
        let unpacked = staging.appendingPathComponent("unpacked")
        try members.write(to: list)
        try fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
        passes.withLock { $0[first.from.archiveFile.path, default: 0] += 1 }

        var reasons: [String: String] = [:]
        func place(_ path: String, _ file: FileCopy) -> Bool {
            do {
                let staged = unpacked.appendingPathComponent(path)
                // rename(2) puts the new file in the old one's place in one step. Where it cannot
                // (another volume), the old one goes first, now that the new one is complete.
                if !replacing.contains(file.to) {
                    try fm.moveItem(at: staged, to: file.to)
                } else if rename(staged.path, file.to.path) != 0 {
                    guard errno == EXDEV else { throw SFTPError(message: String(cString: strerror(errno))) }
                    try fm.removeItem(at: file.to)
                    try fm.moveItem(at: staged, to: file.to)
                }
                pending[path] = nil
                return true
            } catch {
                reasons[path] = error.localizedDescription
                return false
            }
        }
        // With -v, tar prints "x <name>" when it starts a file and ends the line when the file is complete,
        // or goes on with why it cannot unpack it.
        var current: String?
        var general: String?
        var unpackedWhole: Set<String> = [] // tar ended the line of these: they are complete
        do {
            try tar(["-xvf", first.from.archiveFile.path, "-C", unpacked.path, "--null", "-T", list.path],
                    progress: progress) { line, complete in
                guard line.hasPrefix("x ") else { return }
                let name = ArchiveListing.unescape(String(line.dropFirst(2)))
                guard let path = ArchiveListing.normalized(name), let file = pending[path] else {
                    guard complete else { return }
                    // "<name>: <reason>", or "<name>Enter passphrase:…" for a file tar has no password for.
                    for mark in name.ranges(of: /: |Enter passphrase:/) {
                        guard let path = ArchiveListing.normalized(String(name[..<mark.lowerBound])), pending[path] != nil
                        else { continue }
                        let reason = String(name[mark.lowerBound...])
                        reasons[path] = reason.contains("passphrase") ? "Is encrypted, which is not supported."
                                                                      : String(name[mark.upperBound...])
                        break
                    }
                    return
                }
                if current != path {
                    current = path
                    progress.begin(file.to.lastPathComponent, target: unpacked.appendingPathComponent(path), size: file.size)
                }
                // A name the archive holds twice is begun twice: only the last time counts.
                guard complete else {
                    unpackedWhole.remove(path)
                    return
                }
                current = nil
                unpackedWhole.insert(path)
                if !held.contains(path), place(path, file) { progress.finish() }
            }
        } catch let error as SFTPError {
            general = error.message // what tar could not unpack is still in `pending`
        }
        for (path, file) in pending {
            let reason = reasons[path] ?? general // tar's, rather than that there is no file to move
            // When tar gave up, a held file it did not finish is a part of one: it replaces nothing.
            if held.contains(path), reasons[path] == nil, general == nil || unpackedWhole.contains(path), place(path, file) {
                progress.skip(file.size)
            } else {
                failed.append(TransferError(source: file.from, message: reason ?? reasons[path] ?? "Could not be unpacked."))
            }
        }
        return failed
    }

    /// Unpacks a single file for viewing.
    public static func extract(_ source: URL, to target: URL) throws {
        let failed = try extract([FileCopy(from: source, to: target, size: 0, modified: nil)], progress: TransferProgress())
        if let error = failed.first { throw SFTPError(message: error.message) }
    }

    // MARK: - Packing

    /// Where a pack to `target` goes: a zip gets the ending `.zip`, unless the name has it already (in any case).
    public static func zipTarget(_ target: URL) -> URL {
        target.lastPathComponent.lowercased().hasSuffix(".zip") ? target : target.appendingPathExtension("zip")
    }

    /// Packs `sources`, entries of one local folder, into a new zip archive at `target`. The archive is
    /// written under a hidden name next to the target and put in place when it is complete: a cancelled
    /// or failed pack leaves nothing behind, and an existing file at `target` is replaced (only with
    /// `replacing`) by a complete archive or not at all. A folder at `target` is never replaced.
    public static func pack(_ sources: [URL], to target: URL, replacing: Bool = false,
                            progress: TransferProgress = TransferProgress()) -> [TransferError] {
        guard let folder = sources.first?.deletingLastPathComponent() else { return [] }
        let fm = FileManager.default
        let partial = target.deletingLastPathComponent()
            .appendingPathComponent(".tc-pack-\(UUID().uuidString)-\(target.lastPathComponent)")
        defer { try? fm.removeItem(at: partial) }
        do {
            if FileOperations.isDirectory(target) { throw SFTPError(message: "Is a folder, which is not replaced.") }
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
            try tar(["--format", "zip", "-cvf", partial.path, "-C", folder.path, "--"] + names, progress: progress) { line, complete in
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
            if replacing {
                // rename(2) puts the archive in the place of a file in one step, and fails on a folder.
                guard rename(partial.path, target.path) == 0 else {
                    throw SFTPError(message: String(cString: strerror(errno)))
                }
            } else {
                try fm.moveItem(at: partial, to: target)
            }
            return []
        } catch is TransferCancelled {
            return []
        } catch {
            return [TransferError(source: target, message: error.localizedDescription)]
        }
    }

    // MARK: - Changing a zip archive

    /// Whether files can be added to and deleted from the archive called `name`: only a zip. The system
    /// `zip` writes the changed archive as a new file and copies the entries it keeps as they are, without
    /// packing them again; tar (bsdtar) can only write a zip from scratch, and ditto cannot update one.
    public static func isChangeable(_ name: String) -> Bool {
        name.count > 4 && name.lowercased().hasSuffix(".zip")
    }

    private static func checkChangeable(_ file: URL) throws {
        guard isChangeable(file.lastPathComponent) else {
            throw SFTPError(message: "\(file.lastPathComponent) is read-only: only zip archives can be changed.")
        }
    }

    /// Why zip cannot delete or replace `entry`, if it cannot. zip tidies the names it is given, so it
    /// never finds an entry stored as "./a.txt" or "/a.txt"; and it takes names as bytes, which a name
    /// that is not UTF-8 is not listed with.
    private static func unreachable(_ entry: ArchiveEntry) -> String? {
        if entry.member.contains("\u{FFFD}") { return "Its name is not valid text (UTF-8)" }
        if ArchiveListing.normalized(entry.member)?.utf8.elementsEqual(entry.member.utf8) != true {
            return "It is stored as \"\(entry.member)\", a name zip cannot find again"
        }
        return nil
    }

    /// What is to be added to a zip archive, collected in a hidden folder next to it: `tree` holds the
    /// files and folders where they will be in the archive, and `add` has zip take them in one run. The
    /// changed archive is written into the same folder, so nothing of a change that is cancelled or
    /// fails is left once `remove` has run, and the archive itself is as it was.
    final class Staging {
        /// The archive as the panel names it, and the file that is: another one when the first is a link.
        /// It is that file which is read, written next to and replaced; the link stays a link.
        let archive: URL
        let file: URL
        let folder: URL
        var tree: URL { folder.appendingPathComponent("add") }
        /// Paths of files in the archive that the user chose to overwrite.
        private(set) var replaced: Set<String> = []
        /// The archive as it was when the change began: what the change is made from, and what it
        /// replaces in the end. An archive with another stamp by then is left alone.
        let entries: [String: ArchiveEntry]
        let stamp: String

        /// The file at `target` in the archive is to be overwritten by what is put in its place here.
        func replace(_ target: URL) throws {
            if let reason = entries[target.archivePath].flatMap(Archive.unreachable) {
                throw SFTPError(message: reason + ", so it cannot be replaced.")
            }
            replaced.insert(target.archivePath)
        }

        init(for archive: URL) throws {
            try Archive.checkChangeable(archive)
            self.archive = archive
            file = archive.resolvingSymlinksInPath()
            stamp = try Archive.stamp(of: file) // first: an archive that is gone is said to be gone
            // A rename would replace a file that is protected against writing like any other.
            guard FileManager.default.isWritableFile(atPath: file.path) else {
                throw SFTPError(message: "\(archive.lastPathComponent) is protected against writing, so it is not changed.")
            }
            entries = try Archive.index(of: archive)
            let beside = file.deletingLastPathComponent()
            folder = beside.appendingPathComponent(".tc-archive-\(UUID().uuidString)")
            ignoresCase = (try? beside.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
                .volumeSupportsCaseSensitiveNames) != true
            try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
        }

        /// Whether the disk the files are collected on takes README.md and Readme.md for one name, as most Macs' do.
        private let ignoresCase: Bool

        /// Two of `paths` that the folder the files are collected in would take for one: the second
        /// would overwrite the first there.
        func collision(in paths: [String]) -> (String, String)? {
            Self.collision(in: paths, ignoringCase: ignoresCase)
        }

        /// A Mac's disk takes é as one character and as two for one name, and most take upper and lower case for one.
        static func collision(in paths: [String], ignoringCase: Bool) -> (String, String)? {
            var seen: [String: String] = [:]
            for path in paths {
                let composed = path.precomposedStringWithCanonicalMapping
                let key = ignoringCase ? composed.lowercased() : composed
                if let first = seen[key] { return (first, path) }
                seen[key] = path
            }
            return nil
        }

        func remove() {
            try? FileManager.default.removeItem(at: folder)
        }

        /// Where in `tree` to put what goes to `target`, a place inside the archive; the folders on the
        /// way are there afterwards. Refused: a path that would not be listed again as it is (".." in it,
        /// a control character), one that leads through a file of the archive or, in `tree`, through
        /// a link, which would lead out of it, and a place that is taken in `tree` already: by another
        /// file of the same transfer, which would be written over or, if that is a link, through.
        func place(for target: URL) throws -> URL {
            let path = target.archivePath
            let parts = path.split(separator: "/").map(String.init)
            guard !parts.isEmpty, ArchiveListing.normalized(path).map({ $0.utf8.elementsEqual(path.utf8) }) == true,
                  !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
                throw SFTPError(message: "\"\(path)\" is not a name an entry of an archive can have.")
            }
            var folder = tree, inner = ""
            for part in parts.dropLast() {
                inner += (inner.isEmpty ? "" : "/") + part
                if let entry = entries[inner], !entry.isDirectory {
                    throw SFTPError(message: "\(inner) is a file in \(archive.lastPathComponent), not a folder.")
                }
                folder.appendPathComponent(part)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                if (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                    throw SFTPError(message: "\(inner) is a link, not a folder.")
                }
            }
            let place = folder.appendingPathComponent(parts.last!)
            // Looked at without following a link.
            guard (try? FileManager.default.attributesOfItem(atPath: place.path)) == nil else {
                throw SFTPError(message: "Another \"\(parts.last!)\" is being added to the same folder of the archive, "
                    + "or one that differs only in upper and lower case.")
            }
            return place
        }
    }

    /// Adds what `staging` holds to its archive: files that are there already are replaced, folders
    /// that are there already are left as they are, and every other entry is copied over unchanged.
    /// Links are added as links. Throws, with the archive untouched, when zip fails or is cancelled.
    static func add(_ staging: Staging, progress: TransferProgress) throws {
        let fm = FileManager.default
        let file = staging.file, tree = staging.tree, entries = staging.entries
        var names = Data(), sizes: [String: Int64] = [:]
        for path in try fm.subpathsOfDirectory(atPath: tree.path) {
            // zip reads the names line by line, and such an entry would not be listed anyway.
            guard !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
                throw SFTPError(message: "\(path.debugDescription) has a line break or another control character in its "
                    + "name, which an entry of an archive cannot have. Nothing was added.")
            }
            let attributes = try fm.attributesOfItem(atPath: tree.appendingPathComponent(path).path)
            let isFolder = attributes[.type] as? FileAttributeType == .typeDirectory
            if isFolder, entries[path]?.isDirectory == true { continue }
            names.append(Data(path.utf8) + [0x0A])
            if !isFolder { sizes[path] = (attributes[.size] as? NSNumber)?.int64Value ?? 0 }
        }
        guard !names.isEmpty else { return } // every file was skipped
        // zip replaces an entry of exactly the new name. One that is listed at that path under another
        // spelling (é as two characters), or several times, goes first, if its successor has arrived.
        let stale = staging.replaced.filter { sizes[$0] != nil }.compactMap { path in
            entries[path].flatMap { $0.isRepeated || !$0.member.utf8.elementsEqual(path.utf8) ? $0 : nil }
        }
        var source = file
        if !stale.isEmpty {
            source = staging.folder.appendingPathComponent("pruned.zip")
            // Left in, it would be in the archive a second time next to its successor. (For safety: no
            // archive is known in which zip misses an entry that `unreachable` lets through.)
            if let kept = try zip(file, deleting: stale, to: source, in: staging, progress: progress).missed.first {
                throw SFTPError(message: "zip did not find \(kept.path) in the archive to replace it. Nothing was added.")
            }
        }
        let list = staging.folder.appendingPathComponent("names")
        let changed = staging.folder.appendingPathComponent("changed.zip")
        try names.write(to: list)
        var current: String?
        // -y: a link is stored as a link. -nw: no name is a pattern. --out: the archive itself is only read.
        // -b: zip's own temporary file goes where it is removed with the rest, not next to the archive.
        try run("zip", ["-y", "-nw", "-b", staging.folder.path, source.path, "-@", "--out", changed.path], in: tree, input: list,
                progress: progress) { line, complete in
            // "  adding: docs/a.txt" when zip starts a file, " (deflated 60%)" and the end of the line when it is done.
            guard let verb = line.firstRange(of: #/^(  adding|updating): /#) else { return }
            var name = String(line[verb.upperBound...])
            // A line that ends without it was cut short: zip was stopped in that file.
            let done = complete ? name.firstRange(of: #/ \(\w+ -?\d+%\)$/#) : nil
            if let done { name = String(name[..<done.lowerBound]) }
            guard let size = sizes[name] else { return }
            if current != name {
                current = name
                // Not the collected file as the target: it is complete, and would be measured as the progress.
                progress.begin(ArchiveListing.lastComponent(name), target: changed, size: size)
            }
            guard done != nil else { return }
            progress.finish()
            current = nil
        }
        try replace(staging, with: changed)
    }

    /// F7 inside a zip archive: adds a folder to it, with the folders on the way (`a/b/c`).
    public static func makeDirectory(_ url: URL, progress: TransferProgress = TransferProgress()) -> [TransferError] {
        change(url.archiveFile, progress: progress) { staging in
            guard try item(at: url) == nil else { throw SFTPError(message: "\(url.lastPathComponent) already exists.") }
            try FileManager.default.createDirectory(at: try staging.place(for: url), withIntermediateDirectories: true)
            try add(staging, progress: progress)
            return []
        }
    }

    /// F8 inside a zip archive: removes the entries at `urls`, places inside one archive, and of a folder
    /// everything below it. There is no Trash for them. Returns what could not be deleted; when zip fails
    /// or is cancelled, nothing is deleted.
    static func delete(_ urls: [URL], progress: TransferProgress = TransferProgress()) -> [TransferError] {
        guard let file = urls.first?.archiveFile else { return [] }
        return change(file, progress: progress) { staging in
            let entries = staging.entries
            var errors: [TransferError] = []
            let marked = Set(urls.map(\.archivePath).filter { !$0.isEmpty })
            for url in urls where entries[url.archivePath] == nil {
                errors.append(TransferError(source: url, message: "Is no longer in the archive."))
            }
            var doomed: [ArchiveEntry] = []
            for entry in entries.values {
                var path = entry.path // marked itself, or in a marked folder
                while !path.isEmpty, !marked.contains(path) { path = ArchiveListing.parentPath(path) }
                guard !path.isEmpty else { continue }
                if let reason = unreachable(entry) {
                    errors.append(TransferError(source: .archive(file, path: entry.path),
                                                message: reason + ", so it cannot be deleted."))
                } else {
                    doomed.append(entry)
                }
            }
            // A folder that is only there through what is in it has no entry of its own to delete.
            guard doomed.contains(where: { !$0.isImplied }) else { return errors }
            let changed = staging.folder.appendingPathComponent("changed.zip")
            // For safety, as in `add`: what zip did not find is still there, and is said to be.
            let (missed, written) = try zip(staging.file, deleting: doomed, to: changed, in: staging, progress: progress)
            for kept in missed {
                errors.append(TransferError(source: .archive(file, path: kept.path),
                                            message: "zip did not find it in the archive, so it was not deleted."))
            }
            if written { try replace(staging, with: changed) }
            return errors
        }
    }

    /// Runs a change of the zip archive `file` with a staging folder that is gone afterwards.
    private static func change(_ file: URL, progress: TransferProgress,
                               _ work: (Staging) throws -> [TransferError]) -> [TransferError] {
        do {
            let staging = try Staging(for: file)
            defer { staging.remove() }
            return try work(staging)
        } catch is TransferCancelled {
            return []
        } catch {
            return [TransferError(source: file, message: error.localizedDescription)]
        }
    }

    /// Writes `file` without `entries` to `target`. Returns the entries zip did not find, which are
    /// therefore still there; when it found none of them, nothing is `written`. A folder the archive does
    /// not list itself (only what is in it) has no entry to delete: that zip does not find it is as it should be.
    private static func zip(_ file: URL, deleting entries: [ArchiveEntry], to target: URL, in staging: Staging,
                            progress: TransferProgress) throws -> (missed: [ArchiveEntry], written: Bool) {
        let list = staging.folder.appendingPathComponent("doomed")
        // A folder's name ends with a slash in a zip.
        let names = entries.map { $0.member + ($0.isDirectory ? "/" : "") }
        try Data(names.map { $0 + "\n" }.joined().utf8).write(to: list)
        var missed: Set<String> = []
        do {
            try run("zip", ["-d", "-nw", "-b", staging.folder.path, file.path, "-@", "--out", target.path], input: list,
                    progress: progress) { line, complete in
                guard complete, let warning = line.firstMatch(of: /zip warning: name not matched: (.*)$/) else { return }
                missed.insert(String(warning.1))
            }
        } catch let error as SFTPError where error.message.contains("Nothing to do!") {
            return (entries.filter { !$0.isImplied }, false)
        }
        return (Swift.zip(entries, names).filter { !$0.isImplied && missed.contains($1) }.map(\.0), true)
    }

    /// Puts the complete `changed` archive in the place of the one `staging` began with, in one step,
    /// unless that is no longer the archive it is now. The new file is on disk before it takes the
    /// place, and has the old one's permissions; nothing else of the old file (owner, access control
    /// list, extended attributes such as tags, creation date) is carried over.
    private static func replace(_ staging: Staging, with changed: URL) throws {
        let fm = FileManager.default, file = staging.file
        guard try stamp(of: file) == staging.stamp else {
            throw SFTPError(message: "\(file.lastPathComponent) was changed meanwhile, so it is left as it is now.")
        }
        if let permissions = try fm.attributesOfItem(atPath: file.path)[.posixPermissions] {
            try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: changed.path)
        }
        let descriptor = open(changed.path, O_RDONLY)
        if descriptor >= 0 {
            if fcntl(descriptor, F_FULLFSYNC) == -1 { fsync(descriptor) } // not every disk can do the full one
            close(descriptor)
        }
        guard rename(changed.path, file.path) == 0 else { throw SFTPError(message: String(cString: strerror(errno))) }
        let listedAs = [file.path, staging.archive.path]
        cache.withLock { for path in listedAs { $0[path] = nil } }
    }

    // MARK: - tar and zip

    /// Runs the system tar and hands over what it prints line by line, see `run`.
    private static func tar(_ arguments: [String], progress: TransferProgress? = nil,
                            onLine: (_ line: String, _ complete: Bool) throws -> Void) throws {
        try run("tar", arguments, progress: progress, onLine: onLine)
    }

    /// Runs the system `tool` (tar or zip), in `directory` and reading `input` when given, and hands over
    /// what it prints line by line, as it arrives: `complete` is false for a line it has begun but not
    /// ended yet. Throws what the tool complained about when it fails, or what `onLine` throws, which
    /// also stops it. Pausing `progress` suspends the tool, cancelling ends it.
    private static func run(_ tool: String, _ arguments: [String], in directory: URL? = nil, input: URL? = nil,
                            progress: TransferProgress? = nil,
                            onLine: (_ line: String, _ complete: Bool) throws -> Void) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/" + tool)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        // Names as UTF-8 and dates like "Dec  6 10:00", whatever the user's language.
        process.environment = ["LC_ALL": "en_US.UTF-8"]
        let output = Pipe()
        process.standardInput = try input.map(FileHandle.init(forReadingFrom:)) ?? FileHandle.nullDevice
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
            // "tar: …", "zip error: …", "\tzip warning: …": all but tar's closing line, which only says
            // that there were errors.
            if complete, !line.hasPrefix("tar: Error exit delayed"),
               let complaint = line.firstMatch(of: /^\s*(tar|zip)( error| warning)?: (.*)/) {
                complaints.append(String(complaint.3))
            }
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
            var cursor = pending.startIndex
            while let newline = pending[cursor...].firstIndex(of: UInt8(ascii: "\n")) {
                handle(pending[cursor..<newline], true)
                cursor = pending.index(after: newline)
            }
            if cursor != pending.startIndex {
                pending.removeSubrange(pending.startIndex..<cursor)
            }
            if !pending.isEmpty { handle(pending, false) }
        }
        process.waitUntilExit()
        try progress?.checkCancelled()
        if let failure { throw failure }
        guard process.terminationStatus == 0 else {
            throw SFTPError(message: complaints.isEmpty ? "\(tool) failed (\(process.terminationStatus))."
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
    /// For a hard link, the member it is another name of: tar can only unpack the two together.
    var linkTarget: String?
    /// The archive holds this name more than once (é as one character or as two is the same name, as
    /// it is on disk); the last one counts, as it does for tar.
    var isRepeated = false
    /// A folder the archive has no entry for: it is there because something in it is.
    var isImplied = false
}

/// Parses `tar -tv --numeric-owner` output (bsdtar, for any archive format), which looks like `ls -ln`:
/// `-rw-r--r--  0 501    20        123 Dec  6 10:00 docs/my file.txt`
enum ArchiveListing {
    /// Stateful streaming parser used both by `parse(_:now:)` and directly from `Archive.tar`.
    struct Parser {
        private(set) var entries: [String: ArchiveEntry] = [:]
        private var dates: SFTPListing.DateParser

        init(now: Date = Date()) {
            dates = SFTPListing.DateParser(now: now)
        }

        mutating func addLine(_ line: Substring) {
            guard var entry = ArchiveListing.parseLine(line, dates: &dates) else { return }
            entry.isRepeated = entries[entry.path] != nil
            entries[entry.path] = entry
            var folder = ArchiveListing.parentPath(entry.path)
            while !folder.isEmpty, entries[folder] == nil {
                entries[folder] = ArchiveEntry(path: folder, member: folder, isDirectory: true, size: 0, modified: nil,
                                               isImplied: true)
                folder = ArchiveListing.parentPath(folder)
            }
        }
    }

    /// The entries by path, with an entry for every folder on the way: archives often don't list their folders.
    static func parse(_ output: String, now: Date = Date()) -> [String: ArchiveEntry] {
        var parser = Parser(now: now)
        for line in output.split(separator: "\n") {
            parser.addLine(line)
        }
        return parser.entries
    }

    static func parseLine(_ line: String, now: Date) -> ArchiveEntry? {
        var dates = SFTPListing.DateParser(now: now)
        return parseLine(line[...], dates: &dates)
    }

    private static func parseLine(_ line: Substring, dates: inout SFTPListing.DateParser) -> ArchiveEntry? {
        // Files, folders, symlinks and hard links only: no devices, pipes or sockets. Every column up to
        // the name has a fixed form, so nothing in the name can pass for one of them.
        let utf8 = line.utf8
        var i = utf8.startIndex
        let end = utf8.endIndex
        guard i < end else { return nil }

        let typeByte = utf8[i]
        // '-' (0x2D), 'd' (0x64), 'l' (0x6C), 'h' (0x68)
        guard typeByte == 0x2D || typeByte == 0x64 || typeByte == 0x6C || typeByte == 0x68 else { return nil }
        guard SFTPListing.skipToken(&i, end, utf8), SFTPListing.skipSpaces(&i, end, utf8),
              SFTPListing.skipDigits(&i, end, utf8), SFTPListing.skipSpaces(&i, end, utf8), // links
              SFTPListing.skipDigits(&i, end, utf8), SFTPListing.skipSpaces(&i, end, utf8), // uid
              SFTPListing.skipDigits(&i, end, utf8), SFTPListing.skipSpaces(&i, end, utf8)  // gid
        else { return nil }

        guard let size = SFTPListing.parseInt64(&i, end, utf8), SFTPListing.skipSpaces(&i, end, utf8) else { return nil }

        let monthStart = i
        guard SFTPListing.skipToken(&i, end, utf8), utf8.distance(from: monthStart, to: i) == 3,
              SFTPListing.isMonthToken(utf8, from: monthStart),
              SFTPListing.skipSpaces(&i, end, utf8) else { return nil }
        let month = SFTPListing.monthNumber(utf8, from: monthStart) // nil in another language: no date

        let dayStart = i
        guard let day = SFTPListing.parseSmallInt(&i, end, utf8, maxDigits: 2), i != dayStart,
              SFTPListing.skipSpaces(&i, end, utf8) else { return nil }

        let timeStart = i
        guard SFTPListing.skipToken(&i, end, utf8),
              let parsedTime = SFTPListing.parseTimeOrYear(utf8, from: timeStart, to: i) else { return nil }

        guard i < end, utf8[i] == 0x20 else { return nil }
        i = utf8.index(after: i)
        guard i < end else { return nil }

        var name = String(line[i...])
        let isLink = typeByte == 0x6C // 'l'
        var linkTarget: String?
        if isLink, let arrow = name.range(of: " -> ") { name = String(name[..<arrow.lowerBound]) }
        if typeByte == 0x68, let link = name.range(of: " link to ") {
            linkTarget = unescape(String(name[link.upperBound...]))
            name = String(name[..<link.lowerBound])
        }
        name = unescape(name)
        // A name with a line break or another control character is left out: it could not be told from
        // two lines in a listing, and it is of no use but to deceive.
        guard let path = normalized(name),
              !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        let modified = month.flatMap { dates.date(month: $0, day: day, timeOrYear: parsedTime, allowFutureHalfYear: true) }
        return ArchiveEntry(
            path: path,
            member: name.hasSuffix("/") ? String(name.dropLast()) : name,
            isDirectory: typeByte == 0x64,
            size: size,
            modified: modified,
            isSymlink: isLink,
            isDateOnly: parsedTime.isYear,
            linkTarget: linkTarget)
    }

    @inline(__always)
    static func parentPath(_ path: String) -> String {
        guard let slash = path.utf8.lastIndex(of: 0x2F) else { return "" }
        return String(path[..<slash])
    }

    @inline(__always)
    static func lastComponent(_ path: String) -> String {
        guard let slash = path.utf8.lastIndex(of: 0x2F) else { return path }
        return String(path[path.utf8.index(after: slash)...])
    }

    /// The path a member name stands for: no "./", no leading or trailing slash. Nil for the archive's
    /// own top level ("./") and for names that would lead out of the archive ("../x").
    /// By byte: a "/" and a combining mark after it are one Character, yet the "/" still separates.
    static func normalized(_ member: String) -> String? {
        let parts = member.utf8.split(separator: UInt8(ascii: "/")).filter { !$0.elementsEqual(".".utf8) }
        guard !parts.isEmpty, !parts.contains(where: { $0.elementsEqual("..".utf8) }) else { return nil }
        return parts.map { String(Substring($0)) }.joined(separator: "/")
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
