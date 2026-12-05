import Foundation

/// Copy/move between any two locations: local ↔ local, local ↔ remote and remote ↔ remote.
/// Purely local work is delegated to `FileOperations`. Everything else follows the same rules:
/// existing folders are merged, existing files are overwritten or skipped per `ConflictPolicy`.
/// All calls block (network): run them off the main thread.
public enum Transfers {
    /// Same semantics as `FileOperations.plan`, for local or remote destinations.
    public static func plan(sources: [URL], destination: URL) throws -> [(source: URL, target: URL)] {
        let destinationIsDirectory = try isDirectory(destination)
        if sources.count > 1 || destinationIsDirectory {
            return sources.map { ($0, destination.child($0.lastPathComponent)) }
        }
        return sources.map { ($0, destination) }
    }

    public static func conflicts(in plan: [(source: URL, target: URL)]) throws -> [URL] {
        if isLocal(plan) { return FileOperations.conflicts(in: plan) }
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
            for child in try children(of: source.url) {
                try collectConflicts(child, target: target.child(child.name), into: &result)
            }
        } else {
            result.append(target)
        }
    }

    @discardableResult
    public static func transfer(_ kind: TransferKind, plan: [(source: URL, target: URL)], policy: ConflictPolicy) -> [TransferError] {
        if isLocal(plan) { return FileOperations.transfer(kind, plan: plan, policy: policy) }

        var errors: [TransferError] = []
        if plan.count > 1, let dir = plan.first?.target.parentDirectory {
            do {
                if try item(at: dir) == nil { try makeDirectory(dir) }
            } catch {
                return [TransferError(source: dir, message: error.localizedDescription)]
            }
        }
        for (source, target) in plan {
            do {
                guard let sourceItem = try item(at: source) else {
                    errors.append(TransferError(source: source, message: "No longer exists."))
                    continue
                }
                try transferItem(kind, sourceItem, target: target, policy: policy, errors: &errors)
            } catch {
                errors.append(TransferError(source: source, message: error.localizedDescription))
            }
        }
        return errors
    }

    private static func transferItem(_ kind: TransferKind, _ source: FileItem, target: URL, policy: ConflictPolicy,
                                     errors: inout [TransferError]) throws {
        let src = source.url
        if src.isSameMachine(as: target) {
            if src.path == target.path { throw SFTPError(message: "Source and target are the same.") }
            if source.isDirectory && target.path.hasPrefix(src.path + "/") {
                throw SFTPError(message: "Cannot copy or move a folder into itself.")
            }
        }

        if let existing = try item(at: target) {
            if source.isDirectory && existing.isDirectory {
                // Merge: transfer children one by one, collecting per-item errors.
                for child in try children(of: src) {
                    do {
                        try transferItem(kind, child, target: target.child(child.name), policy: policy, errors: &errors)
                    } catch {
                        errors.append(TransferError(source: child.url, message: error.localizedDescription))
                    }
                }
                if kind == .move, try children(of: src).isEmpty { try remove(src, isDirectory: true) }
                return
            }
            if policy == .skip { return }
            if existing.isDirectory != source.isDirectory {
                throw SFTPError(message: "\(target.displayPath) exists and is a \(existing.isDirectory ? "folder" : "file").")
            }
            try remove(target, isDirectory: false)
        }

        if kind == .move && src.isSameMachine(as: target) {
            try rename(src, to: target)
            return
        }
        try copyFresh(src, to: target)
        if kind == .move { try remove(src, isDirectory: source.isDirectory) }
    }

    /// Copies to a target that doesn't exist yet.
    private static func copyFresh(_ source: URL, to target: URL) throws {
        switch (source.isRemote, target.isRemote) {
        case (false, false): try FileManager.default.copyItem(at: source, to: target)
        case (false, true): try SFTP.upload(source, to: target)
        case (true, false): try SFTP.download(source, to: target)
        case (true, true):
            // Relay through this Mac: the two machines may not be able to reach each other directly.
            let staging = FileManager.default.temporaryDirectory.appendingPathComponent("tc-relay-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            let local = staging.appendingPathComponent(source.lastPathComponent)
            try SFTP.download(source, to: local)
            try SFTP.upload(local, to: target)
        }
    }

    // MARK: - Location-agnostic primitives

    private static func isLocal(_ plan: [(source: URL, target: URL)]) -> Bool {
        plan.allSatisfy { !$0.source.isRemote && !$0.target.isRemote }
    }

    static func item(at url: URL) throws -> FileItem? {
        if url.isRemote { return try SFTP.item(at: url) }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }
        return FileItem(url: url, name: url.lastPathComponent, isDirectory: isDir.boolValue,
                        isHidden: false, size: 0, modified: nil)
    }

    static func isDirectory(_ url: URL) throws -> Bool {
        if url.isRemote { return try SFTP.isDirectory(url) }
        return FileOperations.isDirectory(url)
    }

    private static func children(of url: URL) throws -> [FileItem] {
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
