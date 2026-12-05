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
