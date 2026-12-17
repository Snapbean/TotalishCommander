import Foundation
import os

/// Copy/move between any two locations: local ↔ local, local ↔ remote and remote ↔ remote.
/// Existing folders are merged, existing files are handled per `ConflictPolicy`.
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
    public static func conflicts(in plan: Plan) throws -> [Conflict] {
        var result: [Conflict] = []
        for (source, target) in plan {
            // A copy onto itself keeps both, see `transferItem`: nothing to ask about.
            guard !isSelf(source, target), let sourceItem = try item(at: source) else { continue }
            try collectConflicts(sourceItem, target: target, into: &result)
        }
        return result
    }

    private static func collectConflicts(_ source: FileItem, target: URL, into result: inout [Conflict]) throws {
        guard let existing = try item(at: target) else { return }
        if source.isDirectory && existing.isDirectory {
            for child in try liveChildren(of: source.url) {
                try collectConflicts(child, target: target.child(child.name), into: &result)
            }
        } else {
            result.append(Conflict(source: source, existing: existing, target: target))
        }
    }

    /// Collects a policy per conflicting target by asking for one conflict at a time; `remaining` is how
    /// many come after it. An answer with `applyToAll` also settles those. Nil when `ask` returns nil (cancel).
    public static func resolve(
        _ conflicts: [Conflict],
        ask: (Conflict, _ remaining: Int) -> (policy: ConflictPolicy, applyToAll: Bool)?
    ) -> [URL: ConflictChoice]? {
        var choices: [URL: ConflictChoice] = [:]
        for (index, conflict) in conflicts.enumerated() {
            guard let answer = ask(conflict, conflicts.count - index - 1) else { return nil }
            for settled in conflicts[index...].prefix(answer.applyToAll ? .max : 1) {
                choices[settled.target] = ConflictChoice(policy: answer.policy, existing: settled.existing)
            }
            if answer.applyToAll { break }
        }
        return choices
    }

    /// Whether `source` was modified after `existing`. Unknown dates count as not newer.
    /// Remote listings show minutes, or only the day (`isDateOnly`), so a remote side is compared no
    /// more precisely than that: a copy must not look newer than its original.
    static func isNewer(_ source: FileItem, than existing: FileItem) -> Bool {
        guard let a = source.modified, let b = existing.modified else { return false }
        let unit: Calendar.Component
        if source.isDateOnly || existing.isDateOnly {
            unit = .day
        } else if source.url.needsLocalCopy || existing.url.needsLocalCopy {
            unit = .minute // an archive's listing is no more precise than a remote one
        } else {
            return a > b
        }
        let calendar = Calendar.current
        guard let start = calendar.dateInterval(of: unit, for: a)?.start,
              let existingStart = calendar.dateInterval(of: unit, for: b)?.start else { return false }
        return start > existingStart
    }

    /// A name for keeping both: "a.txt" becomes "a (2).txt", or the next number not in `taken`.
    static func freeName(for name: String, isDirectory: Bool, taken: Set<String>) -> String {
        let item = FileItem(url: URL(fileURLWithPath: name), name: name, isDirectory: isDirectory, isHidden: false,
                            size: 0, modified: nil)
        let suffix = item.fileExtension.isEmpty ? "" : "." + item.fileExtension
        let lowercased = Set(taken.map { $0.lowercased() }) // most local volumes ignore case
        var number = 2
        while lowercased.contains("\(item.baseName) (\(number))\(suffix)".lowercased()) { number += 1 }
        return "\(item.baseName) (\(number))\(suffix)"
    }

    /// Executes a copy or move. Continues after per-item failures and returns them.
    /// Without `choices`, every existing file is handled per `policy`. With `choices` (keyed by target,
    /// see `conflicts(in:)` and `resolve`), only the files decided there are touched: one that turned up
    /// since, or that is no longer the file an "overwrite" was given for, is skipped and reported.
    @discardableResult
    public static func transfer(_ kind: TransferKind, plan: Plan, policy: ConflictPolicy,
                                choices: [URL: ConflictChoice]? = nil,
                                progress: TransferProgress = TransferProgress()) -> [TransferError] {
        var errors: [TransferError] = []
        if let (source, target) = plan.first(where: { $0.target.isReadOnlyArchive || (kind == .move && $0.source.isArchive) }) {
            let name = target.isArchive ? target.archiveFile.lastPathComponent : ""
            return [TransferError(source: source, message: target.isReadOnlyArchive
                    ? "\(name) is read-only: only zip archives can be changed."
                    : "Files can only be copied out of an archive, not moved.")]
        }
        // A folder inside an archive needs no making: it comes with what is added to it.
        if plan.count > 1, let dir = plan.first?.target.parentDirectory, !dir.isArchive {
            do {
                if try item(at: dir) == nil { try makeDirectory(dir) }
            } catch {
                return [TransferError(source: dir, message: error.localizedDescription)]
            }
        }

        // An archive that cannot be changed (gone, protected against writing) is said once, not for every file.
        var packing = Packing()
        defer { for staging in packing.stagings.values { staging.remove() } }
        for (_, target) in plan where target.isArchive {
            do {
                _ = try packing.staging(for: target)
            } catch {
                return [TransferError(source: target.archiveFile, message: error.localizedDescription)]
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
                // Remote → remote copies pass through this Mac, and so do files from an archive on their
                // way to a remote machine: every byte travels twice.
                // Into an archive every byte is collected next to it and then packed.
                let relayed = source.needsLocalCopy && target.isRemote && !canRename(source, to: target, kind)
                let weight: Int64 = relayed || target.isArchive ? 2 : 1
                progress.addTotal(tree.size(of: root) * weight)
                jobs.append((tree, target, weight))
            } catch {
                errors.append(TransferError(source: source, message: error.localizedDescription))
            }
        }

        let poller = ProgressPoller(progress)
        defer { poller.stop() }
        var unpacking = Unpacking()
        defer { for relay in unpacking.relays { try? FileManager.default.removeItem(at: relay.staging) } }
        /// One step of the transfer: its failure is reported for `source` and the rest goes on. Only a cancel ends it.
        func step(_ source: URL, _ work: () throws -> Void) throws {
            do {
                try work()
            } catch let cancelled as TransferCancelled {
                throw cancelled
            } catch {
                errors.append(TransferError(source: source, message: error.localizedDescription))
            }
        }
        do {
            for job in jobs {
                try step(job.tree.root.url) {
                    try transferItem(kind, job.tree.root, in: job.tree, to: job.target, policy: policy, choices: choices,
                                     weight: job.weight, progress: progress, unpacking: &unpacking, packing: &packing,
                                     errors: &errors)
                }
            }
            for (archive, files) in Dictionary(grouping: unpacking.files, by: \.from.archiveFile) {
                try step(archive) { errors += try Archive.extract(files, replacing: unpacking.replacing, progress: progress) }
            }
            for relay in unpacking.relays { try step(relay.source) { errors += try relay.send() } }
            for (file, staging) in packing.stagings {
                try step(staging.archive) {
                    try Archive.add(staging, progress: progress)
                    // The archive is complete and in place: now a move may remove what it has moved there.
                    for moved in packing.moved[file] ?? [] { try step(moved.source) { try moved.remove(&errors) } }
                }
            }
        } catch {
            // Cancelled.
            if let leftover = removePartialFile(progress) { errors.append(leftover) }
        }
        return errors
    }

    /// What a transfer takes out of archives. It is collected while the plan is walked and unpacked at
    /// the end, so that an archive is read through once and not once for every marked entry.
    struct Unpacking {
        /// Files to unpack, to a folder on this Mac.
        var files: [FileCopy] = []
        /// Local targets that hold a file the user chose to overwrite: it stays until the new one is
        /// unpacked completely and is replaced then, so a failed or cancelled unpacking loses nothing.
        var replacing: Set<URL> = []
        /// For a remote target they are unpacked into `staging`; `send` takes from there what has arrived
        /// and returns what it could not send.
        var relays: [(source: URL, staging: URL, send: () throws -> [TransferError])] = []
    }

    /// What a transfer puts into zip archives. It is collected next to each archive while the plan is
    /// walked (`Archive.Staging`) and added at the end, so that an archive is written once, and replaced
    /// only by a complete one: a cancelled or failed transfer leaves it as it was.
    struct Packing {
        /// By the path of the archive file.
        var stagings: [String: Archive.Staging] = [:]
        /// What a move into an archive removes once that archive is complete: until then the sources stay.
        var moved: [String: [(source: URL, remove: (inout [TransferError]) throws -> Void)]] = [:]

        mutating func staging(for target: URL) throws -> Archive.Staging {
            let file = target.archiveFile
            if let staging = stagings[file.path] { return staging }
            let staging = try Archive.Staging(for: file)
            stagings[file.path] = staging
            return staging
        }
    }

    /// After a cancel, the file that was being written is incomplete: remove it. Finished files stay.
    /// Returns an error naming the file when it could not be removed (e.g. the connection is down).
    private static func removePartialFile(_ progress: TransferProgress) -> TransferError? {
        guard let (target, _) = progress.currentFile() else { return nil }
        do {
            if try item(at: target) != nil { try remove(target, isDirectory: false) }
            return nil
        } catch {
            return TransferError(source: target, message: "Incomplete file left at \(target.displayPath): "
                                     + error.localizedDescription)
        }
    }

    private static func transferItem(_ kind: TransferKind, _ source: FileItem, in tree: Tree, to target: URL,
                                     policy: ConflictPolicy, choices: [URL: ConflictChoice]?, weight: Int64,
                                     progress: TransferProgress, unpacking: inout Unpacking, packing: inout Packing,
                                     errors: inout [TransferError]) throws {
        try progress.waitWhilePaused()
        let src = source.url
        var target = target
        if src.isSameMachine(as: target) {
            if isSelf(src, target) {
                // Pasted into its own folder: as in Finder, a copy gets a free name next to the original.
                guard kind == .copy else { throw SFTPError(message: "Source and target are the same.") }
                let folder = target.parentDirectory ?? target
                let taken = Set(try liveChildren(of: folder).map(\.name))
                target = folder.child(freeName(for: target.lastPathComponent, isDirectory: source.isDirectory, taken: taken))
            }
            // By byte: "/" and a combining mark after it are one Character, which hasPrefix would not match.
            if source.isDirectory && realPath(target).utf8.starts(with: (realPath(src) + "/").utf8) {
                throw SFTPError(message: "Cannot copy or move a folder into itself.")
            }
        }
        // Decided before anything at the target is touched: a link is not sent (see `SFTP.upload`), so
        // it must not cost the file it would have replaced, nor be removed by a move.
        if source.isSymlink, !src.isRemote, target.isRemote {
            progress.skip(source.size * weight)
            throw SFTPError(message: SFTP.linkRefusal)
        }

        if let existing = try item(at: target) {
            if source.isDirectory && existing.isDirectory {
                // Merge: transfer children one by one, collecting per-item errors.
                for child in tree.children(of: src) {
                    do {
                        try transferItem(kind, child, in: tree, to: target.child(child.name), policy: policy,
                                         choices: choices, weight: weight, progress: progress, unpacking: &unpacking,
                                         packing: &packing, errors: &errors)
                    } catch let cancelled as TransferCancelled {
                        throw cancelled
                    } catch {
                        errors.append(TransferError(source: child.url, message: error.localizedDescription))
                    }
                }
                let removeEmptied = { if try liveChildren(of: src).isEmpty { try remove(src, isDirectory: true) } }
                if kind == .move, target.isArchive {
                    packing.moved[target.archiveFile.path, default: []].append((src, { _ in try removeEmptied() }))
                } else if kind == .move {
                    try removeEmptied()
                }
                return
            }
            var decided = policy
            if let choices {
                // Only what was decided about this very file applies; anything else is left alone, and said so.
                var problem: String?
                if let choice = choices[target] {
                    decided = choice.policy
                    let seen = choice.existing
                    if decided == .overwrite || decided == .overwriteIfNewer,
                       seen.size != existing.size || seen.modified != existing.modified
                        || seen.isDirectory != existing.isDirectory {
                        problem = "changed after you chose to overwrite it"
                    }
                } else {
                    problem = "already exists"
                }
                if let problem {
                    progress.skip(tree.size(of: source) * weight)
                    errors.append(TransferError(source: src, message: "\(target.displayPath) \(problem), skipped."))
                    return
                }
            }
            switch decided {
            case .skip:
                progress.skip(tree.size(of: source) * weight)
                return
            case .overwriteIfNewer where !isNewer(source, than: existing):
                progress.skip(tree.size(of: source) * weight)
                return
            case .rename:
                let folder = target.parentDirectory ?? target
                let taken = Set(try liveChildren(of: folder).map(\.name))
                target = folder.child(freeName(for: target.lastPathComponent, isDirectory: source.isDirectory, taken: taken))
            case .overwrite, .overwriteIfNewer:
                if existing.isDirectory != source.isDirectory {
                    throw SFTPError(message: "\(target.displayPath) exists and is a \(existing.isDirectory ? "folder" : "file").")
                }
                // Out of an archive the new file only comes at the end of the transfer, if it comes at all:
                // the existing one stays until then. Locally it is replaced by the unpacked file, on a
                // remote machine by the upload.
                // In an archive the entry stays as well, until zip writes the new one in its place.
                if target.isArchive {
                    try packing.staging(for: target).replace(target)
                } else if src.isArchive {
                    unpacking.replacing.insert(target)
                } else {
                    try remove(target, isDirectory: false)
                }
            }
        }

        if target.isArchive {
            // Collected next to the archive, as a copy to a folder on this Mac; zip adds it when the transfer ends.
            let staging = try packing.staging(for: target)
            let place = try staging.place(for: target)
            // Two names the folder there takes for one (README.md and Readme.md from a disk that tells
            // them apart) would arrive as one file, and a move would still remove both.
            let (dirs, files) = tree.layout(source, at: place)
            if let (first, second) = staging.collision(in: dirs.map(path) + files.map { path($0.to) }) {
                progress.skip(tree.size(of: source) * weight)
                throw SFTPError(message: "\(URL(fileURLWithPath: first).lastPathComponent) and "
                    + "\(URL(fileURLWithPath: second).lastPathComponent) in it are one name to the folder they are "
                    + "collected in: they differ only in upper and lower case, or in how an accented letter is "
                    + "stored. Add them one at a time.")
            }
            let unsent = try copyFresh(source, in: tree, to: place, progress: progress, unpacking: &unpacking)
            errors += unsent
            if kind == .move {
                let except = Set(unsent.map { path($0.source) })
                packing.moved[target.archiveFile.path, default: []].append((src, {
                    try removeCopied(source, in: tree, except: except, errors: &$0)
                }))
            }
            return
        }
        if canRename(src, to: target, kind) {
            try rename(src, to: target)
            progress.skip(tree.size(of: source) * weight)
            return
        }
        let unsent = try copyFresh(source, in: tree, to: target, progress: progress, unpacking: &unpacking)
        errors += unsent
        if kind == .move { try removeCopied(source, in: tree, except: Set(unsent.map { path($0.source) }), errors: &errors) }
    }

    /// After a move's copy: removes what was copied, which is the inventory, not whatever is in the
    /// source now, and not what the copy left out (`unsent`, by path). A file that changed since (e.g.
    /// edited during a pause, after it was copied) is kept and reported; a folder that still has content
    /// stays, with that content.
    private static func removeCopied(_ source: FileItem, in tree: Tree, except unsent: Set<String>,
                                     errors: inout [TransferError]) throws {
        let (dirs, allFiles) = tree.layout(source, at: source.url)
        let files = allFiles.filter { !unsent.contains(path($0.from)) }
        // One fresh look at the source.
        var current: [String: FileItem] = [:]
        if source.url.isRemote, source.isDirectory {
            for item in try SFTP.listTree(source.url) { current[path(item.url)] = item }
        } else {
            for file in files { current[path(file.from)] = try item(at: file.from) }
        }
        var copied: [URL] = []
        for file in files {
            guard let now = current[path(file.from)] else { continue } // gone already
            if file.isSource(now) {
                copied.append(file.from)
            } else {
                errors.append(TransferError(source: file.from, message: "Changed during the move, kept."))
            }
        }
        let deepestFirst = dirs.reversed()
        if source.url.isRemote {
            // "-": a folder that isn't empty stays.
            let commands = try copied.map { "rm \(try SFTP.quote($0.remotePath))" }
                + deepestFirst.map { "-rmdir \(try SFTP.quote($0.remotePath))" }
            if !commands.isEmpty { try SFTP.run(source.url.host!, commands) }
        } else {
            for file in copied { try FileManager.default.removeItem(at: file) }
            for dir in deepestFirst { rmdir(dir.path) } // fails, as it should, when not empty
        }
    }

    /// Copies to a target that doesn't exist yet. Out of an archive, only the folders are made here:
    /// the files are left in `unpacking`, for the one pass over the archive at the end of the transfer.
    /// Returns the files that were left out (symbolic links on their way to a remote machine).
    private static func copyFresh(_ source: FileItem, in tree: Tree, to target: URL, progress: TransferProgress,
                                  unpacking: inout Unpacking) throws -> [TransferError] {
        let fm = FileManager.default
        let (dirs, files) = tree.layout(source, at: target)
        let fromArchive = source.url.isArchive
        switch (source.url.needsLocalCopy, target.isRemote) {
        case (false, false):
            for dir in dirs { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
            for file in files {
                try progress.waitWhilePaused()
                progress.begin(file.to.lastPathComponent, target: file.to, size: file.size)
                try copyLocalFile(file, progress: progress)
                // A copy held by a pause reads on from the file it had opened. If the source was replaced
                // or edited meanwhile, the copy is neither the old nor the new version: don't keep it.
                guard file.isSource(try item(at: file.from)) else {
                    try? fm.removeItem(at: file.to)
                    throw SFTPError(message: "\(file.from.lastPathComponent) changed while being copied.")
                }
                progress.finish()
            }
        case (false, true):
            return try SFTP.upload(files, creating: dirs, host: target.host!, progress: progress)
        case (true, false):
            for dir in dirs { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
            if fromArchive { unpacking.files += files }
            else { try SFTP.download(files, host: source.url.host!, progress: progress) }
        case (true, true):
            // Relay through this Mac: the two machines may not be able to reach each other directly,
            // and an archive is unpacked here before its files can be sent.
            let staging = fm.temporaryDirectory.appendingPathComponent("tc-relay-\(UUID().uuidString)")
            let (stagedDirs, staged) = tree.layout(source, at: staging.appendingPathComponent(source.name))
            /// Sends on what has arrived in the staging folder (a link counts, wherever it leads).
            func send() throws -> [TransferError] {
                let arrived = zip(staged, files).filter { (try? fm.attributesOfItem(atPath: $0.0.to.path)) != nil }
                let uploads = try arrived.map {
                    FileCopy(from: $0.to, to: $1.to, size: $0.size, modified: try item(at: $0.to)?.modified)
                }
                return try SFTP.upload(uploads, creating: dirs, host: target.host!, progress: progress)
            }
            // Out of an archive: unpacked, sent and removed when the transfer ends.
            if fromArchive { unpacking.relays.append((source.url, staging, send)) }
            defer { if !fromArchive { try? fm.removeItem(at: staging) } }
            for dir in [staging] + stagedDirs { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
            if fromArchive {
                unpacking.files += staged
            } else {
                try SFTP.download(staged, host: source.url.host!, progress: progress)
                return try send()
            }
        }
        return []
    }

    /// Test seam, on unless a test turns it off (the app never does): without cloning, a copy within
    /// one volume takes time like one across volumes, so a test can pause it mid-file.
    static let cloningEnabled = OSAllocatedUnfairLock(initialState: true)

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
            if (try? context.progress.waitWhilePaused()) == nil { return COPYFILE_QUIT } // a pause holds the copy here
            if what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS {
                var copied: off_t = 0
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                context.progress.update(Int64(copied), for: context.target)
            }
            return COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(context).toOpaque())
        let clone = cloningEnabled.withLock { $0 } ? COPYFILE_CLONE : 0
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_NOFOLLOW | COPYFILE_EXCL | clone)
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
        /// When the inventory was taken.
        private let listed = Date()

        init(root: FileItem) throws {
            self.root = root
            guard root.isDirectory else {
                byParent = [:]
                return
            }
            let entries = root.url.isArchive ? try Archive.listTree(root.url)
                : root.url.isRemote ? try SFTP.listTree(root.url) : try Transfers.localTree(root.url)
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
            guard item.isDirectory else {
                return ([], [FileCopy(from: item.url, to: target, size: item.size, modified: item.modified,
                                      resumable: Transfers.changesShow(in: item, listed: listed))])
            }
            var dirs = [target], files: [FileCopy] = []
            for child in children(of: item.url) {
                let sub = layout(child, at: target.child(child.name))
                dirs += sub.dirs
                files += sub.files
            }
            return (dirs, files)
        }
    }

    /// Whether a later change of `item` is sure to show in its date. Local dates are exact. A remote
    /// listing shows minutes, so a file modified within about two minutes of the inventory (or after
    /// it, by the server's clock) may be written again without its listed date moving; one listed
    /// without a time must be from before today.
    static func changesShow(in item: FileItem, listed: Date) -> Bool {
        guard item.url.isRemote else { return true }
        guard let modified = item.modified else { return false }
        if item.isDateOnly { return modified < Calendar.current.startOfDay(for: listed) }
        return modified < listed.addingTimeInterval(-120)
    }

    /// Everything below `dir`. What can't be read is left out, unless `strict`: then it is an error
    /// that names it, so that an unreadable folder is not taken for an empty one.
    static func localTree(_ dir: URL, strict: Bool = false) throws -> [FileItem] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        var failure: Error?
        let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys) { url, error in
            failure = failure ?? SFTPError(message: "Cannot read \(url.path): \(error.localizedDescription)")
            return !strict
        }
        guard let walker else { throw SFTPError(message: "Cannot read \(dir.path)") }
        var items: [FileItem] = []
        while let url = walker.nextObject() as? URL {
            try Task.checkCancellation()
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else {
                if strict { throw SFTPError(message: "Cannot read \(url.path)") }
                continue
            }
            let isLink = v.isSymbolicLink ?? false
            items.append(FileItem(url: url, name: url.lastPathComponent, isDirectory: (v.isDirectory ?? false) && !isLink,
                                  isHidden: false, size: Int64(v.fileSize ?? 0), modified: v.contentModificationDate,
                                  isSymlink: isLink))
        }
        if strict, let failure { throw failure }
        return items
    }

    /// Comparable path for either kind of URL.
    static func path(_ url: URL) -> String {
        url.isRemote ? url.remotePath : url.standardizedFileURL.path
    }

    /// Like `path`, with the links on the way to a local entry resolved (not the entry itself, which is
    /// copied as the link it may be): one file reached through a symlinked folder and by its real path is one.
    private static func realPath(_ url: URL) -> String {
        guard !url.isRemote, let parent = url.parentDirectory else { return path(url) }
        return path(parent.resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent))
    }

    /// Whether `target` is `source` itself, also when one of them is reached through a symlinked folder.
    static func isSelf(_ source: URL, _ target: URL) -> Bool {
        source.isSameMachine(as: target) && realPath(source) == realPath(target)
    }

    /// Moves within one machine (and, locally, one volume) are renames: instant, nothing to copy.
    private static func canRename(_ source: URL, to target: URL, _ kind: TransferKind) -> Bool {
        guard kind == .move, source.isSameMachine(as: target) else { return false }
        if source.isRemote { return true }
        let key: Set<URLResourceKey> = [.volumeIdentifierKey]
        let a = try? source.resourceValues(forKeys: key).volumeIdentifier
        // Resolved: a folder that is a symlink tells the volume the link is on, not the one it leads to.
        let b = try? (target.parentDirectory ?? target).resolvingSymlinksInPath().resourceValues(forKeys: key).volumeIdentifier
        return a != nil && a?.isEqual(b) == true
    }

    static func item(at url: URL) throws -> FileItem? {
        if url.isArchive { return try Archive.item(at: url) }
        if url.isRemote { return try SFTP.item(at: url) }
        var url = url
        url.removeAllCachedResourceValues() // a URL remembers size and date; the file may have changed since
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        guard FileManager.default.fileExists(atPath: url.path) || (try? url.resourceValues(forKeys: keys).isSymbolicLink) == true,
              let v = try? url.resourceValues(forKeys: keys) else { return nil }
        let isLink = v.isSymbolicLink ?? false
        return FileItem(url: url, name: url.lastPathComponent, isDirectory: (v.isDirectory ?? false) && !isLink,
                        isHidden: false, size: Int64(v.fileSize ?? 0), modified: v.contentModificationDate,
                        isSymlink: isLink)
    }

    static func isDirectory(_ url: URL) throws -> Bool {
        if url.isArchive { return try url.archivePath.isEmpty || Archive.item(at: url)?.isDirectory == true }
        if url.isRemote { return try SFTP.isDirectory(url) }
        return FileOperations.isDirectory(url)
    }

    private static func liveChildren(of url: URL) throws -> [FileItem] {
        let items = url.isArchive ? try Archive.list(url, showHidden: true)
            : url.isRemote ? try SFTP.list(url, showHidden: true) : try DirectoryLister.list(url, showHidden: true)
        return items.filter { !$0.isParentLink }.map(\.unfollowed)
    }

    /// Renames onto a free name; an existing target the user chose to overwrite has been removed before.
    /// So nothing is replaced here, also not a file that turned up at the target a moment ago. (A change
    /// of case only is the one exception: the plain SFTP rename takes the old name for an existing target.)
    private static func rename(_ source: URL, to target: URL) throws {
        if source.isRemote {
            let caseOnly = source.remotePath.lowercased() == target.remotePath.lowercased()
            try SFTP.rename(source, to: target, replacing: caseOnly)
        } else {
            try FileManager.default.moveItem(at: source, to: target)
        }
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

    /// F8: local items go to the Trash, remote ones and entries of a zip archive are deleted permanently.
    /// A symlink is removed as the link it is, whatever it points at: what a remote entry is comes from
    /// its listing, never from following it. `progress` pauses and cancels the rewriting of an archive.
    public static func delete(_ urls: [URL], progress: TransferProgress = TransferProgress()) -> [TransferError] {
        let local = urls.filter { !$0.isRemote && !$0.isArchive }
        var errors = FileOperations.trash(local)
        for (_, entries) in Dictionary(grouping: urls.filter(\.isArchive), by: \.archiveFile) {
            errors += Archive.delete(entries, progress: progress)
        }
        var listings: [URL: [FileItem]] = [:] // each folder is listed once, however many of its entries go
        for url in urls where url.isRemote {
            do {
                let item: FileItem?
                if let parent = url.parentDirectory {
                    if listings[parent] == nil { listings[parent] = try SFTP.list(parent, showHidden: true) }
                    item = listings[parent]!.first { !$0.isParentLink && $0.name == url.lastPathComponent }
                } else {
                    item = try SFTP.item(at: url)
                }
                guard let item else {
                    throw SFTPError(message: "\(url.displayPath) no longer exists.")
                }
                try SFTP.remove(url, isDirectory: item.isDirectory)
            } catch {
                errors.append(TransferError(source: url, message: error.localizedDescription))
            }
        }
        return errors
    }
}
