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
        self.isDateOnly = isDateOnly
        self.shownIn = shownIn
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.isHidden = isHidden
        self.size = size
        self.modified = modified
        self.isParentLink = isParentLink
        self.isSymlink = isSymlink
    }

    /// Name without extension (directories keep their full name, like Total Commander).
    public var baseName: String {
        guard !isDirectory, !isParentLink else { return name }
        let ext = (name as NSString).pathExtension
        // Dotfiles like ".zshrc" have no extension.
        guard !ext.isEmpty, name.count > ext.count + 1 else { return name }
        return String(name.dropLast(ext.count + 1))
    }

    public var fileExtension: String {
        guard !isDirectory, !isParentLink, baseName != name else { return "" }
        return (name as NSString).pathExtension
    }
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
        let parent = items.filter(\.isParentLink)
        let dirs = items.filter { $0.isDirectory && !$0.isParentLink }
        let files = items.filter { !$0.isDirectory }
        return parent + sortGroup(dirs, folderSizes) + sortGroup(files, folderSizes)
    }

    private func sortGroup(_ group: [FileItem], _ folderSizes: [URL: Int64]) -> [FileItem] {
        group.sorted { a, b in
            var result = compare(a, b, folderSizes)
            if result == .orderedSame { result = a.name.localizedStandardCompare(b.name) }
            return ascending ? result == .orderedAscending : result == .orderedDescending
        }
    }

    private func compare(_ a: FileItem, _ b: FileItem, _ folderSizes: [URL: Int64]) -> ComparisonResult {
        switch key {
        case .name:
            return a.name.localizedStandardCompare(b.name)
        case .ext:
            return a.fileExtension.localizedStandardCompare(b.fileExtension)
        case .size:
            let sa = a.isDirectory ? folderSizes[a.url] ?? -1 : a.size
            let sb = b.isDirectory ? folderSizes[b.url] ?? -1 : b.size
            return sa == sb ? .orderedSame : (sa < sb ? .orderedAscending : .orderedDescending)
        case .date:
            let da = a.modified ?? .distantPast, db = b.modified ?? .distantPast
            return da == db ? .orderedSame : (da < db ? .orderedAscending : .orderedDescending)
        }
    }
}

public enum DirectoryLister {
    private static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey, .fileSizeKey, .contentModificationDateKey,
    ]

    /// Lists a directory: ".." first (unless at root), then directories, then files, each group sorted by `sort`.
    public static func list(_ directory: URL, showHidden: Bool, sort: FileSortOrder = .default) throws -> [FileItem] {
        // Read resolved: a folder that is itself a symlink (like the OneDrive link in the home folder) can't be
        // listed otherwise, and what is read comes under real paths. The entries are named under `directory`,
        // the path the panel shows: opening one stays below a link, and two panels on one folder agree.
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory.resolvingSymlinksInPath(), includingPropertiesForKeys: keys, options: [])

        var items: [FileItem] = urls.compactMap { real in
            let v = try? real.resourceValues(forKeys: Set(keys))
            let hidden = v?.isHidden ?? real.lastPathComponent.hasPrefix(".")
            if hidden && !showHidden { return nil }
            let url = directory.appendingPathComponent(real.lastPathComponent, isDirectory: real.hasDirectoryPath)
            // A symlink to a folder is listed and opened as the folder, like Total Commander does.
            let isLink = v?.isSymbolicLink == true
            var isDirectory = v?.isDirectory ?? false
            if isLink {
                var isDir: ObjCBool = false
                isDirectory = FileManager.default.fileExists(atPath: real.path, isDirectory: &isDir) && isDir.boolValue
            }
            return FileItem(
                url: url,
                name: real.lastPathComponent,
                isDirectory: isDirectory,
                isHidden: hidden,
                size: Int64(v?.fileSize ?? 0),
                modified: v?.contentModificationDate,
                isSymlink: isLink)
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
