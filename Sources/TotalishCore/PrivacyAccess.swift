import Foundation

/// macOS privacy protection refuses a file access with EPERM ("Operation not permitted"); Unix permissions
/// refuse with EACCES ("Permission denied"). Only the first can be lifted in System Settings.
public enum PrivacyAccess {
    /// Whether `error`, or an error underneath it, is EPERM.
    public static func isBlockedByPrivacy(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        while let error = current {
            if error.domain == NSPOSIXErrorDomain { return error.code == Int(EPERM) }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// Folders only Full Disk Access unlocks. Reading them fails without asking: no prompt. (Not another
    /// app's container: since macOS 14, reading one asks for access to other apps' data.)
    public static let fullDiskAccessProbes: [URL] = [
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Safari"),
        URL(fileURLWithPath: "/Library/Application Support/com.apple.TCC"),
    ]

    /// Whether the first of `probes` that can be told apart is readable. nil when none can: all are missing,
    /// or refused for another reason than privacy protection.
    public static func hasFullDiskAccess(probes: [URL] = fullDiskAccessProbes) -> Bool? {
        for probe in probes {
            do {
                _ = try FileManager.default.contentsOfDirectory(atPath: probe.path)
                return true
            } catch {
                if isBlockedByPrivacy(error) { return false }
            }
        }
        return nil
    }
}
