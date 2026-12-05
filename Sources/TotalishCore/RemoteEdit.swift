import Foundation

/// A remote file being edited through a local copy: saves to the copy are uploaded back.
/// Before uploading, the remote file is compared with what was downloaded so a concurrent
/// change on the server isn't silently overwritten.
/// Blocking (network): call off the main thread, one call at a time per instance.
public final class RemoteEdit: @unchecked Sendable {
    public enum SyncResult: Equatable, Sendable {
        case unchanged
        case uploaded
        /// The remote file changed since it was downloaded (or last uploaded): ask before overwriting.
        case remoteChanged
    }

    public let remote: URL
    public let local: URL
    private var localStamp: Date?
    private var remoteStamp: FileItem?

    /// Downloads `remote` into `folder` (created if needed).
    public init(remote: URL, folder: URL) throws {
        self.remote = remote
        local = folder.appendingPathComponent(remote.lastPathComponent)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        remoteStamp = try SFTP.item(at: remote)
        try SFTP.download(remote, to: local)
        localStamp = Self.modified(local)
    }

    /// The local copy was saved since the last sync.
    public var hasLocalChanges: Bool {
        guard let now = Self.modified(local) else { return false }
        return now != localStamp
    }

    /// The local copy still exists (temporary folders get cleaned up eventually).
    public var isAlive: Bool { FileManager.default.fileExists(atPath: local.path) }

    /// Uploads local changes. Without `force`, stops at `.remoteChanged` if the server copy changed meanwhile.
    public func sync(force: Bool = false) throws -> SyncResult {
        guard hasLocalChanges else { return .unchanged }
        let current = try SFTP.item(at: remote)
        if !force, !Self.sameVersion(current, remoteStamp) { return .remoteChanged }
        let saved = Self.modified(local)
        try SFTP.upload(file: local, to: remote)
        localStamp = saved
        remoteStamp = try SFTP.item(at: remote)
        return .uploaded
    }

    /// Don't upload the current local state (the user declined to overwrite); the next save asks again.
    public func skipCurrentChanges() {
        localStamp = Self.modified(local)
    }

    /// Read from disk each time: URL resource values are cached per URL instance and would miss saves.
    private static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// SFTP listings give size and a minute-precision date; that's what can be compared.
    private static func sameVersion(_ a: FileItem?, _ b: FileItem?) -> Bool {
        a?.size == b?.size && a?.modified == b?.modified
    }
}
