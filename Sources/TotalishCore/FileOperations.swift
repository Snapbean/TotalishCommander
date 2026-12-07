import Foundation
import os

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

/// What was decided for a conflict, and about which existing file: an answer must not be applied to a
/// different file that has since taken its place.
public struct ConflictChoice: Sendable, Equatable {
    public let policy: ConflictPolicy
    public let existing: FileItem

    public init(policy: ConflictPolicy, existing: FileItem) {
        self.policy = policy
        self.existing = existing
    }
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

/// A single file to copy, with its size for progress reporting. Size and date are those of the
/// inventory: a source that no longer matches them has changed and can't be resumed.
struct FileCopy {
    let from: URL
    let to: URL
    let size: Int64
    let modified: Date?
    /// Whether a change of the source during a pause would show in its date. A remote listing has
    /// minutes or days only, so a file modified around the time of the inventory can change again
    /// unnoticed: such a file is never resumed, it starts over.
    var resumable = true

    /// Whether `item`, a fresh look at the source, is still the file that was inventoried.
    func isSource(_ item: FileItem?) -> Bool {
        guard let item else { return false }
        return item.size == size && item.modified == modified
    }
}

public enum FileOperations {
    /// Test seam, unset unless a test sets it (the app never does): a folder that takes the place of
    /// the Trash, so that tests of deletes leave nothing in the real one.
    static let trashFolder = OSAllocatedUnfairLock<URL?>(initialState: nil)

    /// Moves items to the Trash.
    @discardableResult
    public static func trash(_ urls: [URL]) -> [TransferError] {
        urls.compactMap { url in
            do {
                if let folder = trashFolder.withLock({ $0 }) {
                    try FileManager.default.moveItem(at: url, to: folder.appendingPathComponent(UUID().uuidString))
                } else {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                }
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
