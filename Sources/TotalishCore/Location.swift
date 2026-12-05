import Foundation

/// Remote locations are `sftp://host/path` URLs; local ones are file URLs.
public extension URL {
    static func remote(host: String, path: String) -> URL {
        var c = URLComponents()
        c.scheme = "sftp"
        c.host = host
        c.path = path.hasPrefix("/") ? path : "/" + path
        return c.url!
    }

    var isRemote: Bool { scheme == "sftp" }

    /// The path on the remote machine (or the local path).
    var remotePath: String { path.isEmpty ? "/" : path }

    /// What the user sees and types: "/Users/mira" or "workserver:/home/mira".
    var displayPath: String { isRemote ? "\(host ?? ""):\(remotePath)" : path }

    /// True when both URLs live on the same machine (both local, or the same remote host).
    func isSameMachine(as other: URL) -> Bool {
        isRemote == other.isRemote && (!isRemote || host == other.host)
    }

    /// Parent directory, or nil at the root.
    var parentDirectory: URL? {
        if isRemote {
            let p = remotePath
            guard p != "/" else { return nil }
            return .remote(host: host!, path: (p as NSString).deletingLastPathComponent)
        }
        let parent = deletingLastPathComponent().standardizedFileURL
        return parent.path == standardizedFileURL.path ? nil : parent
    }

    func child(_ name: String) -> URL {
        isRemote ? .remote(host: host!, path: (remotePath as NSString).appendingPathComponent(name))
                 : appendingPathComponent(name)
    }
}

public enum Location {
    /// Resolves user input against the panel's current directory:
    /// - "host:/path" opens a remote location ("host:" alone means its root),
    /// - absolute and relative paths stay on the current machine,
    /// - "~" expands to the local home folder for local panels.
    public static func parse(_ input: String, relativeTo base: URL) -> URL {
        if let match = input.firstMatch(of: /^([A-Za-z0-9][A-Za-z0-9._-]+):(.*)$/) {
            let path = String(match.2)
            return .remote(host: String(match.1), path: normalize(path.isEmpty ? "/" : path))
        }
        if base.isRemote {
            let path = input.hasPrefix("/") ? input : (base.remotePath as NSString).appendingPathComponent(input)
            return .remote(host: base.host!, path: normalize(path))
        }
        let expanded = (input as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return URL(fileURLWithPath: expanded).standardizedFileURL }
        return base.appendingPathComponent(expanded).standardizedFileURL
    }

    /// Collapses "." and ".." without touching the file system.
    static func normalize(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(part)
            }
        }
        return "/" + parts.joined(separator: "/")
    }
}
