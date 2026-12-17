import Foundation

/// Remote locations are `sftp://host/path` URLs; local ones are file URLs. The inside of an archive on
/// this Mac is `archive:/Users/mira/a.zip/docs/b.txt?2`: the path of the archive file followed by the
/// path inside it, and the number of components that lie inside. The files a search found below a folder,
/// shown in a panel in place of a folder, are `search:/Users/mira/dev` or `search://workserver/home/mira`.
public extension URL {
    /// The list of what a search found below `root`, a local or remote folder.
    static func searchResults(in root: URL) -> URL {
        var c = URLComponents()
        c.scheme = "search"
        c.host = root.isRemote ? root.host : nil
        c.path = root.remotePath
        return c.url!
    }

    var isSearch: Bool { scheme == "search" }

    /// The folder that was searched.
    var searchRoot: URL { host.map { .remote(host: $0, path: path) } ?? URL(fileURLWithPath: path, isDirectory: true) }

    /// `path` inside the archive `file`; empty for its top level.
    static func archive(_ file: URL, path: String = "") -> URL {
        let inner = path.split(separator: "/")
        var c = URLComponents()
        c.scheme = "archive"
        c.path = ([file.path] + inner.map(String.init)).joined(separator: "/")
        c.query = String(inner.count)
        return c.url!
    }

    var isArchive: Bool { scheme == "archive" }

    /// Inside an archive that cannot be changed: any but a zip.
    var isReadOnlyArchive: Bool { isArchive && !Archive.isChangeable(archiveFile.lastPathComponent) }

    private var archiveDepth: Int { Int(query ?? "") ?? 0 }

    /// The archive file a location inside an archive belongs to.
    var archiveFile: URL {
        URL(fileURLWithPath: "/" + path.split(separator: "/").dropLast(archiveDepth).joined(separator: "/"),
            isDirectory: false)
    }

    /// The path inside the archive, without a leading slash; empty at its top level.
    var archivePath: String {
        path.split(separator: "/").suffix(archiveDepth).joined(separator: "/")
    }

    /// Not a file on this Mac's disk: opening or previewing it takes a temporary copy.
    var needsLocalCopy: Bool { isRemote || isArchive }

    /// The folder on disk to work in: inside an archive that is the folder holding the archive,
    /// in search results the folder that was searched.
    var diskFolder: URL { isSearch ? searchRoot : isArchive ? archiveFile.deletingLastPathComponent() : self }

    static func remote(host: String, path: String) -> URL {
        var c = URLComponents()
        c.scheme = "sftp"
        c.host = host
        // By byte: "/" and a combining mark after it are one Character, which hasPrefix("/") would not match.
        c.path = path.utf8.first == UInt8(ascii: "/") ? path : "/" + path
        return c.url!
    }

    var isRemote: Bool { scheme == "sftp" }

    /// The path on the remote machine (or the local path).
    var remotePath: String { path.isEmpty ? "/" : path }

    /// What the user sees and types: "/Users/mira" or "workserver:/home/mira".
    var displayPath: String {
        isSearch ? "Found in \(searchRoot.displayPath)" : isRemote ? "\(host ?? ""):\(remotePath)" : path
    }

    /// True when both URLs live on the same machine (both local, or the same remote host).
    func isSameMachine(as other: URL) -> Bool {
        isRemote == other.isRemote && (!isRemote || host == other.host)
    }

    /// Parent directory, or nil at the root.
    var parentDirectory: URL? {
        if isSearch { return searchRoot } // search results lead back to the folder that was searched
        if isArchive {
            // The top level of an archive leads back to the folder the archive is in.
            let inner = archivePath
            return inner.isEmpty ? diskFolder : .archive(archiveFile, path: (inner as NSString).deletingLastPathComponent)
        }
        if isRemote {
            let p = remotePath
            guard p != "/" else { return nil }
            return .remote(host: host!, path: (p as NSString).deletingLastPathComponent)
        }
        let parent = deletingLastPathComponent().standardizedFileURL
        return parent.path == standardizedFileURL.path ? nil : parent
    }

    func child(_ name: String) -> URL {
        if isArchive { return .archive(archiveFile, path: (archivePath as NSString).appendingPathComponent(name)) }
        return isRemote ? .remote(host: host!, path: (remotePath as NSString).appendingPathComponent(name))
                        : appendingPathComponent(name)
    }
}

public enum Location {
    /// Resolves user input against the panel's current directory:
    /// - "host:/path" opens a remote location ("host:" alone means its root),
    /// - absolute and relative paths stay on the current machine,
    /// - "~" expands to the local home folder for local panels,
    /// - inside an archive, paths are relative to the folder that holds the archive.
    public static func parse(_ input: String, relativeTo base: URL) -> URL {
        let base = base.diskFolder
        if let match = input.firstMatch(of: /^([A-Za-z0-9][A-Za-z0-9._-]+):(.*)$/) {
            let path = String(match.2)
            return .remote(host: String(match.1), path: normalize(path.isEmpty ? "/" : path))
        }
        if base.isRemote {
            let path = input.utf8.first == UInt8(ascii: "/") ? input : (base.remotePath as NSString).appendingPathComponent(input)
            return .remote(host: base.host!, path: normalize(path))
        }
        let expanded = (input as NSString).expandingTildeInPath
        if expanded.utf8.first == UInt8(ascii: "/") { return URL(fileURLWithPath: expanded).standardizedFileURL }
        return base.appendingPathComponent(expanded).standardizedFileURL
    }

    /// Where a copy, a move or a new folder goes that was typed for a panel showing `base`. For the inside
    /// of an archive, a relative path stays inside it and so does an absolute one that leads into the
    /// archive file ("/Users/mira/a.zip/docs"); ".." at its top level leads out, to the folder it is in.
    /// Everything else is read like `parse`.
    public static func parseTarget(_ input: String, relativeTo base: URL) -> URL {
        let typed = parse(input, relativeTo: base)
        guard base.isArchive, !typed.isRemote else { return typed }
        let file = base.archiveFile.path
        let expanded = (input as NSString).expandingTildeInPath
        let path = expanded.utf8.first == UInt8(ascii: "/") ? normalize(expanded)
                                                            : normalize(file + "/" + base.archivePath + "/" + expanded)
        if path == file { return .archive(base.archiveFile) }
        guard path.utf8.starts(with: (file + "/").utf8) else { return URL(fileURLWithPath: path).standardizedFileURL }
        return .archive(base.archiveFile, path: String(decoding: path.utf8.dropFirst(file.utf8.count + 1), as: UTF8.self))
    }

    /// Collapses "." and ".." without touching the file system. By byte, as a file system reads a path:
    /// a "/" and a combining mark after it are one Character, yet the "/" still separates.
    static func normalize(_ path: String) -> String {
        var parts: [Substring.UTF8View] = []
        for part in path.utf8.split(separator: UInt8(ascii: "/")) {
            if part.elementsEqual(".".utf8) { continue }
            if part.elementsEqual("..".utf8) {
                if !parts.isEmpty { parts.removeLast() }
            } else {
                parts.append(part)
            }
        }
        return "/" + parts.map { String(Substring($0)) }.joined(separator: "/")
    }
}
