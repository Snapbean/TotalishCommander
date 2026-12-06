import Foundation

/// Copy/move between any two locations: local ↔ local, local ↔ remote and remote ↔ remote.
/// Existing folders are merged, existing files are overwritten or skipped per `ConflictPolicy`.
/// Every source tree is listed once up front, which gives the byte total for `TransferProgress`;
/// files are then copied one by one (batched per sftp session) so progress can follow along.
/// All calls block (disk and network): run them off the main thread.
public enum Transfers {
    public typealias Plan = [(source: URL, target: URL)]

    /// Resolves where each source ends up.
    /// - If `destination` is an existing directory, sources go inside it under their own names.
    /// - Otherwise a single source is copied/moved to exactly `destination` (copy-as / rename).
    /// - Multiple sources with a non-existing destination: the destination directory is created.
    public static func plan(sources: [URL], destination: URL) throws -> Plan {
        let destinationIsDirectory = try isDirectory(destination)
        if sources.count > 1 || destinationIsDirectory {
            return sources.map { ($0, destination.child($0.lastPathComponent)) }
        }
        return sources.map { ($0, destination) }
    }

    /// Targets that already exist and would be overwritten (directories merge, so they are not conflicts by themselves).
    public static func conflicts(in plan: Plan) throws -> [URL] {
        var result: [URL] = []
        for (source, target) in plan {
            guard let sourceItem = try item(at: source) else { continue }
            try collectConflicts(sourceItem, target: target, into: &result)
        }
        return result
    }

    private static func collectConflicts(_ source: FileItem, target: URL, into result: inout [URL]) throws {
        guard let existing = try item(at: target) else { return }
        if source.isDirectory && existing.isDirectory {
            for child in try liveChildren(of: source.url) {
                try collectConflicts(child, target: target.child(child.name), into: &result)
            }
        } else {
            result.append(target)
        }
    }

    /// Executes a copy or move. Continues after per-item failures and returns them.
    @discardableResult
    public static func transfer(_ kind: TransferKind, plan: Plan, policy: ConflictPolicy,
                                progress: TransferProgress = TransferProgress()) -> [TransferError] {
        var errors: [TransferError] = []
        if plan.count > 1, let dir = plan.first?.target.parentDirectory {
            do {
                if try item(at: dir) == nil { try makeDirectory(dir) }
            } catch {
                return [TransferError(source: dir, message: error.localizedDescription)]
            }
        }

        // Inventory first, so the total is known before any bytes move.
        var jobs: [(tree: Tree, target: URL, weight: Int64)] = []
        for (source, target) in plan {
            do {
                guard let root = try item(at: source) else {
                    errors.append(TransferError(source: source, message: "No longer exists."))
                    continue
                }
                let tree = try Tree(root: root)
                // Remote → remote copies pass through this Mac: every byte travels twice.
                let weight: Int64 = source.isRemote && target.isRemote && !canRename(source, to: target, kind) ? 2 : 1
                progress.addTotal(tree.size(of: root) * weight)
                jobs.append((tree, target, weight))
            } catch {
                errors.append(TransferError(source: source, message: error.localizedDescription))
            }
        }

        let poller = ProgressPoller(progress)
        defer { poller.stop() }
        for job in jobs {
            do {
                try progress.checkCancelled()
                try transferItem(kind, job.tree.root, in: job.tree, to: job.target, policy: policy,
                                 weight: job.weight, progress: progress, errors: &errors)
            } catch is TransferCancelled {
                removePartialFile(progress)
                break
            } catch {
                errors.append(TransferError(source: job.tree.root.url, message: error.localizedDescription))
            }
        }
        return errors
    }

    /// After a cancel, the file that was being written is incomplete: remove it. Finished files stay.
    private static func removePartialFile(_ progress: TransferProgress) {
        guard let (target, _) = progress.currentFile() else { return }
        if target.isRemote { _ = try? SFTP.run(target.host!, ["-rm \(SFTP.quote(target.remotePath))"]) }
        else { try? FileManager.default.removeItem(at: target) }
    }

    private static func transferItem(_ kind: TransferKind, _ source: FileItem, in tree: Tree, to target: URL,
                                     policy: ConflictPolicy, weight: Int64, progress: TransferProgress,
                                     errors: inout [TransferError]) throws {
        try progress.checkCancelled()
        let src = source.url
        if src.isSameMachine(as: target) {
            if path(src) == path(target) { throw SFTPError(message: "Source and target are the same.") }
            if source.isDirectory && path(target).hasPrefix(path(src) + "/") {
                throw SFTPError(message: "Cannot copy or move a folder into itself.")
            }
        }

        if let existing = try item(at: target) {
            if source.isDirectory && existing.isDirectory {
                // Merge: transfer children one by one, collecting per-item errors.
                for child in tree.children(of: src) {
                    do {
                        try transferItem(kind, child, in: tree, to: target.child(child.name), policy: policy,
                                         weight: weight, progress: progress, errors: &errors)
                    } catch let cancelled as TransferCancelled {
                        throw cancelled
                    } catch {
                        errors.append(TransferError(source: child.url, message: error.localizedDescription))
                    }
                }
                if kind == .move, try liveChildren(of: src).isEmpty { try remove(src, isDirectory: true) }
                return
            }
            if policy == .skip {
                progress.skip(tree.size(of: source) * weight)
                return
            }
            if existing.isDirectory != source.isDirectory {
                throw SFTPError(message: "\(target.displayPath) exists and is a \(existing.isDirectory ? "folder" : "file").")
            }
            try remove(target, isDirectory: false)
        }

        if canRename(src, to: target, kind) {
            try rename(src, to: target)
            progress.skip(tree.size(of: source) * weight)
            return
        }
        try copyFresh(source, in: tree, to: target, progress: progress)
        if kind == .move { try remove(src, isDirectory: source.isDirectory) }
    }

    /// Copies to a target that doesn't exist yet.
    private static func copyFresh(_ source: FileItem, in tree: Tree, to target: URL, progress: TransferProgress) throws {
        let fm = FileManager.default
        let (dirs, files) = tree.layout(source, at: target)
        switch (source.url.isRemote, target.isRemote) {
        case (false, false):
            for dir in dirs { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
            for file in files {
                try progress.checkCancelled()
                progress.begin(file.to.lastPathComponent, target: file.to, size: file.size)
                try copyLocalFile(file, progress: progress)
                progress.finish()
            }
        case (false, true):
            try SFTP.upload(files, creating: dirs, host: target.host!, progress: progress)
        case (true, false):
            for dir in dirs { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
            try SFTP.download(files, host: source.url.host!, progress: progress)
        case (true, true):
            // Relay through this Mac: the two machines may not be able to reach each other directly.
            let staging = fm.temporaryDirectory.appendingPathComponent("tc-relay-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: staging) }
            let (stagedDirs, staged) = tree.layout(source, at: staging.appendingPathComponent(source.name))
            for dir in [staging] + stagedDirs { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
            try SFTP.download(staged, host: source.url.host!, progress: progress)
            let uploads = zip(staged, files).map { FileCopy(from: $0.to, to: $1.to, size: $0.size) }
            try SFTP.upload(uploads, creating: dirs, host: target.host!, progress: progress)
        }
    }

    /// copyfile(3) rather than FileManager: it reports progress and can be stopped mid-file.
    /// Clones on APFS when possible; symlinks are copied as links.
    private static func copyLocalFile(_ file: FileCopy, progress: TransferProgress) throws {
        final class Context {
            let progress: TransferProgress
            let target: URL
            init(_ progress: TransferProgress, _ target: URL) { self.progress = progress; self.target = target }
        }
        let context = Context(progress, file.to)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let callback: copyfile_callback_t = { what, stage, state, _, _, ctx in
            let context = Unmanaged<Context>.fromOpaque(ctx!).takeUnretainedValue()
            if context.progress.isCancelled { return COPYFILE_QUIT }
            if what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS {
                var copied: off_t = 0
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                context.progress.update(Int64(copied), for: context.target)
            }
            return COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(context).toOpaque())
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_NOFOLLOW | COPYFILE_EXCL | COPYFILE_CLONE)
        let result = withExtendedLifetime(context) { copyfile(file.from.path, file.to.path, state, flags) }
        guard result == 0 else {
            try progress.checkCancelled()
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                          userInfo: [NSLocalizedDescriptionKey: "\(file.from.lastPathComponent): \(String(cString: strerror(errno)))"])
        }
    }

    // MARK: - Location-agnostic primitives

    /// A source item and everything below it, listed once.
    struct Tree {
        let root: FileItem
        private let byParent: [String: [FileItem]]

        init(root: FileItem) throws {
            self.root = root
            guard root.isDirectory else {
                byParent = [:]
                return
            }
            let entries = root.url.isRemote ? try SFTP.listTree(root.url) : try Transfers.localTree(root.url)
            byParent = Dictionary(grouping: entries) { path($0.url.parentDirectory ?? $0.url) }
        }

        /// In name order, so files are copied in a predictable order.
        func children(of url: URL) -> [FileItem] {
            (byParent[path(url)] ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }

        func size(of item: FileItem) -> Int64 {
            item.isDirectory ? children(of: item.url).reduce(0) { $0 + size(of: $1) } : item.size
        }

        /// Folders to create (parents first) and files to copy when `item` is copied to `target`.
        func layout(_ item: FileItem, at target: URL) -> (dirs: [URL], files: [FileCopy]) {
            guard item.isDirectory else { return ([], [FileCopy(from: item.url, to: target, size: item.size)]) }
            var dirs = [target], files: [FileCopy] = []
            for child in children(of: item.url) {
                let sub = layout(child, at: target.child(child.name))
                dirs += sub.dirs
                files += sub.files
            }
            return (dirs, files)
        }
    }

    static func localTree(_ dir: URL) throws -> [FileItem] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys) else {
            throw SFTPError(message: "Cannot read \(dir.path)")
        }
        return walker.compactMap { element in
            guard let url = element as? URL, let v = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            let isLink = v.isSymbolicLink ?? false
            return FileItem(url: url, name: url.lastPathComponent, isDirectory: (v.isDirectory ?? false) && !isLink,
                            isHidden: false, size: Int64(v.fileSize ?? 0), modified: nil, isSymlink: isLink)
        }
    }

    /// Comparable path for either kind of URL.
    static func path(_ url: URL) -> String {
        url.isRemote ? url.remotePath : url.standardizedFileURL.path
    }

    /// Moves within one machine (and, locally, one volume) are renames: instant, nothing to copy.
    private static func canRename(_ source: URL, to target: URL, _ kind: TransferKind) -> Bool {
        guard kind == .move, source.isSameMachine(as: target) else { return false }
        if source.isRemote { return true }
        let key: Set<URLResourceKey> = [.volumeIdentifierKey]
        let a = try? source.resourceValues(forKeys: key).volumeIdentifier
        let b = try? (target.parentDirectory ?? target).resourceValues(forKeys: key).volumeIdentifier
        return a != nil && a?.isEqual(b) == true
    }

    static func item(at url: URL) throws -> FileItem? {
        if url.isRemote { return try SFTP.item(at: url) }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        guard FileManager.default.fileExists(atPath: url.path) || (try? url.resourceValues(forKeys: keys).isSymbolicLink) == true,
              let v = try? url.resourceValues(forKeys: keys) else { return nil }
        let isLink = v.isSymbolicLink ?? false
        return FileItem(url: url, name: url.lastPathComponent, isDirectory: (v.isDirectory ?? false) && !isLink,
                        isHidden: false, size: Int64(v.fileSize ?? 0), modified: nil, isSymlink: isLink)
    }

    static func isDirectory(_ url: URL) throws -> Bool {
        if url.isRemote { return try SFTP.isDirectory(url) }
        return FileOperations.isDirectory(url)
    }

    private static func liveChildren(of url: URL) throws -> [FileItem] {
        let items = url.isRemote ? try SFTP.list(url, showHidden: true) : try DirectoryLister.list(url, showHidden: true)
        return items.filter { !$0.isParentLink }
    }

    private static func rename(_ source: URL, to target: URL) throws {
        if source.isRemote { try SFTP.rename(source, to: target) }
        else { try FileManager.default.moveItem(at: source, to: target) }
    }

    /// Permanent delete (used for overwrite and after a cross-machine move).
    private static func remove(_ url: URL, isDirectory: Bool) throws {
        if url.isRemote { try SFTP.remove(url, isDirectory: isDirectory) }
        else { try FileManager.default.removeItem(at: url) }
    }

    public static func makeDirectory(_ url: URL) throws {
        if url.isRemote { try SFTP.makeDirectory(url) }
        else { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    }

    /// F8: local items go to the Trash, remote ones are deleted permanently.
    public static func delete(_ urls: [URL]) -> [TransferError] {
        let local = urls.filter { !$0.isRemote }
        var errors = FileOperations.trash(local)
        for url in urls where url.isRemote {
            do {
                try SFTP.remove(url, isDirectory: try SFTP.isDirectory(url))
            } catch {
                errors.append(TransferError(source: url, message: error.localizedDescription))
            }
        }
        return errors
    }
}
