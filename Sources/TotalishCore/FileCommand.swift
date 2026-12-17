import Foundation

/// The file commands that need somewhere to write. Menu validation asks here whether one applies to
/// what the panels show, so its menu item, and with it its key and its line in the command palette,
/// is switched off where the command could only refuse.
public enum FileCommand: CaseIterable, Sendable {
    case copy, move, delete, edit, rename, multiRename, newFolder, pack

    /// Whether the command can work with the active panel showing `active` and the other one `other`.
    /// Of the archives only a zip is changed, and only so far: files are copied or moved into it,
    /// entries deleted and folders created. Nothing in an archive is edited or renamed, nothing is moved
    /// out of one, and any other archive is read-only. Search results are a list of files, not a folder:
    /// nothing is copied to them or created in them. Packing works on this Mac only, between folders.
    public func applies(in active: URL, other: URL) -> Bool {
        func isFolder(_ url: URL) -> Bool { !url.isArchive && !url.isSearch }
        func takesFiles(_ url: URL) -> Bool { !url.isReadOnlyArchive && !url.isSearch }
        switch self {
        case .copy: return takesFiles(other)
        case .move: return takesFiles(other) && !active.isArchive
        case .delete: return !active.isReadOnlyArchive
        case .edit, .rename: return !active.isArchive
        case .multiRename: return isFolder(active)
        case .newFolder: return takesFiles(active)
        case .pack: return isFolder(active) && isFolder(other) && !active.isRemote && !other.isRemote
        }
    }

    /// Where the cursor goes when `doomed` are deleted from the list `items`: to the entry after the
    /// last of them, or else to the nearest one before it. Nil when nothing but ".." is left.
    public static func cursor(afterDeleting doomed: Set<URL>, from items: [FileItem]) -> String? {
        let stays = { (item: FileItem) in !item.isParentLink && !doomed.contains(item.url) }
        guard let last = items.lastIndex(where: { doomed.contains($0.url) }) else { return nil }
        return (items[last...].first(where: stays) ?? items[..<last].last(where: stays))?.title
    }
}

/// Drag and drop is F5 / F6 with the mouse: a drop is taken where the command would be.
public enum FileDrop {
    /// What a drag out of a panel carries: the marked files, or the dragged one when none is marked.
    public static func sources(marked: [URL], dragged: URL) -> [URL] {
        marked.isEmpty ? [dragged] : marked
    }

    /// Whether files dragged out of a panel showing `source` may be dropped, as a move or as a copy, into
    /// a panel showing `target`. Files dragged out of another app (no `source`) are files on this Mac.
    public static func allows(move: Bool, from source: URL?, to target: URL) -> Bool {
        (move ? FileCommand.move : .copy).applies(in: source ?? URL(fileURLWithPath: "/", isDirectory: true), other: target)
    }
}
