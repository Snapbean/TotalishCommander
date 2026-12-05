import Foundation

public enum TransferKind: Sendable {
    case copy, move
}

public enum ConflictPolicy: Sendable {
    /// Replace existing files; directories are merged.
    case overwrite
    /// Leave existing files untouched; directories are still merged.
    case skip
}

public struct TransferError: Error, CustomStringConvertible {
    public let source: URL
    public let message: String
    public var description: String { "\(source.lastPathComponent): \(message)" }
}

public enum FileOperations {
    /// Resolves where each source ends up.
    /// - If `destination` is an existing directory, sources go inside it under their own names.
    /// - Otherwise a single source is copied/moved to exactly `destination` (copy-as / rename).
    /// - Multiple sources with a non-existing destination: the destination directory is created.
    public static func plan(sources: [URL], destination: URL) -> [(source: URL, target: URL)] {
        if isDirectory(destination) || sources.count > 1 {
            return sources.map { ($0, destination.appendingPathComponent($0.lastPathComponent)) }
        }
        return sources.map { ($0, destination) }
    }

    /// Targets that already exist and would be overwritten (directories merge, so they are not conflicts by themselves).
    public static func conflicts(in plan: [(source: URL, target: URL)]) -> [URL] {
        var result: [URL] = []
        for (source, target) in plan {
            collectConflicts(source: source, target: target, into: &result)
        }
        return result
    }

    private static func collectConflicts(source: URL, target: URL, into result: inout [URL]) {
        guard exists(target) else { return }
        if isDirectory(source) && isDirectory(target) {
            let children = (try? FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)) ?? []
            for child in children {
                collectConflicts(source: child, target: target.appendingPathComponent(child.lastPathComponent), into: &result)
            }
        } else {
            result.append(target)
        }
    }

    /// Executes a copy or move. Continues after per-item failures and returns them.
    @discardableResult
    public static func transfer(_ kind: TransferKind, plan: [(source: URL, target: URL)], policy: ConflictPolicy) -> [TransferError] {
        var errors: [TransferError] = []
        if plan.count > 1, let dir = plan.first?.target.deletingLastPathComponent(), !exists(dir) {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                return [TransferError(source: dir, message: error.localizedDescription)]
            }
        }
        for (source, target) in plan {
            transferItem(kind, source: source, target: target, policy: policy, errors: &errors)
        }
        return errors
    }

    private static func transferItem(_ kind: TransferKind, source: URL, target: URL, policy: ConflictPolicy, errors: inout [TransferError]) {
        let fm = FileManager.default
        let src = source.standardizedFileURL.path
        let dst = target.standardizedFileURL.path

        if src == dst {
            errors.append(TransferError(source: source, message: "Source and target are the same."))
            return
        }
        if isDirectory(source) && dst.hasPrefix(src + "/") {
            errors.append(TransferError(source: source, message: "Cannot \(kind == .copy ? "copy" : "move") a folder into itself."))
            return
        }

        do {
            if exists(target) {
                if isDirectory(source) && isDirectory(target) {
                    // Merge directory contents.
                    for child in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                        transferItem(kind, source: child, target: target.appendingPathComponent(child.lastPathComponent),
                                     policy: policy, errors: &errors)
                    }
                    if kind == .move, (try? fm.contentsOfDirectory(atPath: source.path))?.isEmpty == true {
                        try fm.removeItem(at: source)
                    }
                    return
                }
                switch policy {
                case .skip: return
                case .overwrite: try fm.removeItem(at: target)
                }
            }
            switch kind {
            case .copy: try fm.copyItem(at: source, to: target)
            case .move: try fm.moveItem(at: source, to: target)
            }
        } catch {
            errors.append(TransferError(source: source, message: error.localizedDescription))
        }
    }

    /// Moves items to the Trash.
    @discardableResult
    public static func trash(_ urls: [URL]) -> [TransferError] {
        urls.compactMap { url in
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                return nil
            } catch {
                return TransferError(source: url, message: error.localizedDescription)
            }
        }
    }

    public static func makeDirectory(named name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}
