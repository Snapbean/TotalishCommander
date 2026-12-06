import Foundation

public enum TransferKind: Sendable {
    case copy, move
}

public enum ConflictPolicy: Sendable {
    /// Replace existing files; directories are merged.
    case overwrite
    /// Replace existing files that are older than their source, leave the others untouched.
    case overwriteIfNewer
    /// Leave existing files untouched; directories are still merged.
    case skip
    /// Keep both: the new file gets a free name like "name (2).txt".
    case rename
}

/// A target that already exists and is not simply merged: what would be copied there and what is there now.
public struct Conflict: Sendable {
    public let source: FileItem
    public let existing: FileItem
    public let target: URL
}

public struct TransferError: Error, CustomStringConvertible {
    public let source: URL
    public let message: String
    public var description: String { "\(source.lastPathComponent): \(message)" }

    public init(source: URL, message: String) {
        self.source = source
        self.message = message
    }
}

/// A single file to copy, with its size for progress reporting.
struct FileCopy {
    let from: URL
    let to: URL
    let size: Int64
}

public enum FileOperations {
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

    static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}
