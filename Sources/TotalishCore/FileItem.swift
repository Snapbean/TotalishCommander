import Foundation

public struct FileItem: Equatable, Sendable {
    public let url: URL
    public let name: String
    public let isDirectory: Bool
    public let isHidden: Bool
    public let size: Int64
    public let modified: Date?
    /// The synthetic ".." entry pointing to the parent directory.
    public let isParentLink: Bool
    /// Remote symlinks: SFTP listings don't say whether the target is a directory. A local symlink to a
    /// folder is listed as a directory.
    public let isSymlink: Bool
    /// `modified` is known to the day only: SFTP listings show no time for files older than half a year
    /// or dated after this Mac's clock.
    public let isDateOnly: Bool
    /// In a list of files from several folders (search results): the folder the file is in, as a path
    /// below the folder that was searched, ending in "/". Empty in a folder's listing.
    public let shownIn: String
    /// Name without extension (directories keep their full name, like Total Commander).
    public let baseName: String
    public let fileExtension: String

    /// What the entry is called in its list: its name, after the folder it is shown in.
    public var title: String { shownIn + name }

    /// The entry as copying and comparing take it: a symlink is the link, not the folder the panel opens.
    var unfollowed: FileItem {
        guard isSymlink, isDirectory else { return self }
        return FileItem(url: url, name: name, isDirectory: false, isHidden: isHidden, size: size, modified: modified,
                        isParentLink: isParentLink, isSymlink: true, isDateOnly: isDateOnly, shownIn: shownIn)
    }

    public init(url: URL, name: String, isDirectory: Bool, isHidden: Bool, size: Int64, modified: Date?,
                isParentLink: Bool = false, isSymlink: Bool = false, isDateOnly: Bool = false, shownIn: String = "") {
        var nativeName = name
        nativeName.makeContiguousUTF8()
        self.isDateOnly = isDateOnly
        self.shownIn = shownIn
        self.url = url
        self.name = nativeName
        self.isDirectory = isDirectory
        self.isHidden = isHidden
        self.size = size
        self.modified = modified
        self.isParentLink = isParentLink
        self.isSymlink = isSymlink
        if isDirectory || isParentLink {
            self.baseName = nativeName
            self.fileExtension = ""
        } else {
            let (base, ext) = Self.splitName(nativeName)
            self.baseName = base
            self.fileExtension = ext
        }
    }

    /// Splits a file name into (baseName, fileExtension) without NSString bridging.
    /// Matches NSString.pathExtension: dotfiles (".zshrc", "..foo"), trailing-dot names ("foo.") and names whose
    /// last dot is followed by a space, a slash or a bidi control ("Report v2.1 final") have no extension.
    static func splitName(_ name: String) -> (String, String) {
        let utf8 = name.utf8
        guard let dot = utf8.lastIndex(of: UInt8(ascii: ".")),
              utf8[..<dot].contains(where: { $0 != UInt8(ascii: ".") }) else {
            return (name, "")
        }
        let afterDot = utf8.index(after: dot)
        guard afterDot != utf8.endIndex else {
            return (name, "")
        }
        let ext = name[afterDot...]
        // Bytes >= 0x80 are rare in extensions: only then look at the scalars.
        if ext.utf8.contains(where: { $0 == 0x20 || $0 == 0x2F || $0 >= 0x80 }),
           ext.unicodeScalars.contains(where: { notInExtension.contains($0.value) }) {
            return (name, "")
        }
        return (String(name[..<dot]), String(ext))
    }

    /// Characters NSString.pathExtension does not accept in an extension: space, "/" and the bidi controls.
    private static let notInExtension: Set<UInt32> = [
        0x20, 0x2F, 0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069,
    ]
}

public enum SortKey: String, Sendable, CaseIterable {
    case name, ext, size, date
}

public struct FileSortOrder: Equatable, Sendable {
    public var key: SortKey
    public var ascending: Bool

    public init(key: SortKey, ascending: Bool = true) {
        self.key = key
        self.ascending = ascending
    }

    public static let `default` = FileSortOrder(key: .name)

    /// Compact form for persisting, e.g. "size:desc".
    public var storageValue: String { "\(key.rawValue):\(ascending ? "asc" : "desc")" }

    public init?(storageValue: String) {
        let parts = storageValue.split(separator: ":")
        guard parts.count == 2, let key = SortKey(rawValue: String(parts[0])),
              parts[1] == "asc" || parts[1] == "desc" else { return nil }
        self.init(key: key, ascending: parts[1] == "asc")
    }

    /// Orders items: ".." first, then directories, then files. Directories have no extension or size,
    /// so for those keys they fall back to name. Ties are broken by name.
    /// A directory in `folderSizes` (by URL) has that size; the others count as smaller than all of those.
    public func sorted(_ items: [FileItem], folderSizes: [URL: Int64] = [:]) -> [FileItem] {
        var parent: [FileItem] = []
        var dirs: [FileItem] = []
        var files: [FileItem] = []
        files.reserveCapacity(items.count)
        for item in items {
            if item.isParentLink {
                parent.append(item)
            } else if item.isDirectory {
                dirs.append(item)
            } else {
                files.append(item)
            }
        }
        sortInPlace(&dirs, folderSizes)
        sortInPlace(&files, folderSizes)
        var result: [FileItem] = []
        result.reserveCapacity(items.count)
        result.append(contentsOf: parent)
        result.append(contentsOf: dirs)
        result.append(contentsOf: files)
        return result
    }

    private func sortInPlace(_ group: inout [FileItem], _ folderSizes: [URL: Int64]) {
        guard group.count > 1 else { return }
        let asc = ascending
        switch key {
        case .name:
            group.sort { a, b in
                let result = a.name.localizedStandardCompare(b.name)
                return asc ? result == .orderedAscending : result == .orderedDescending
            }
        case .ext:
            group.sort { a, b in
                var result: ComparisonResult
                if a.fileExtension == b.fileExtension {
                    result = a.name.localizedStandardCompare(b.name)
                } else {
                    result = a.fileExtension.localizedStandardCompare(b.fileExtension)
                    if result == .orderedSame { result = a.name.localizedStandardCompare(b.name) }
                }
                return asc ? result == .orderedAscending : result == .orderedDescending
            }
        case .size:
            group.sort { a, b in
                let sa = a.isDirectory ? folderSizes[a.url] ?? -1 : a.size
                let sb = b.isDirectory ? folderSizes[b.url] ?? -1 : b.size
                if sa != sb { return asc ? sa < sb : sa > sb }
                let result = a.name.localizedStandardCompare(b.name)
                return asc ? result == .orderedAscending : result == .orderedDescending
            }
        case .date:
            group.sort { a, b in
                let da = a.modified ?? .distantPast, db = b.modified ?? .distantPast
                if da != db { return asc ? da < db : da > db }
                let result = a.name.localizedStandardCompare(b.name)
                return asc ? result == .orderedAscending : result == .orderedDescending
            }
        }
    }
}

public enum DirectoryLister {
    private static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey, .fileSizeKey, .contentModificationDateKey,
    ]
    private static let keySet = Set(keys)

    /// Lists a directory: ".." first (unless at root), then directories, then files, each group sorted by `sort`.
    public static func list(_ directory: URL, showHidden: Bool, sort: FileSortOrder = .default) throws -> [FileItem] {
        // Resolved: a folder that is itself a symlink (like the OneDrive link in the home folder) can't be
        // listed otherwise. The entries come under their real paths either way, as through a link further up,
        // which is how walks (copy, compare, search) name them too.
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory.resolvingSymlinksInPath(), includingPropertiesForKeys: keys, options: [])

        var items: [FileItem] = []
        items.reserveCapacity(urls.count + 1)
        for url in urls {
            let v = try? url.resourceValues(forKeys: keySet)
            let name = url.lastPathComponent
            let hidden = v?.isHidden ?? name.hasPrefix(".")
            if hidden && !showHidden { continue }
            // A symlink to a folder is listed and opened as the folder, like Total Commander does.
            let isLink = v?.isSymbolicLink == true
            var isDirectory = v?.isDirectory ?? false
            if isLink {
                var isDir: ObjCBool = false
                isDirectory = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
            }
            items.append(FileItem(
                url: url,
                name: name,
                isDirectory: isDirectory,
                isHidden: hidden,
                size: Int64(v?.fileSize ?? 0),
                modified: v?.contentModificationDate,
                isSymlink: isLink))
        }

        items = sort.sorted(items)

        let parent = directory.deletingLastPathComponent()
        if parent.standardizedFileURL.path != directory.standardizedFileURL.path {
            items.insert(FileItem(url: parent, name: "..", isDirectory: true, isHidden: false,
                                  size: 0, modified: nil, isParentLink: true), at: 0)
        }
        return items
    }
}
