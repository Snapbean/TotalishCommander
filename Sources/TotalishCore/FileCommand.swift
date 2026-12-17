import Foundation

/// The file commands that need somewhere to write. Menu validation asks here whether one applies to
/// what the panels show, so its menu item, and with it its key and its line in the command palette,
/// is switched off where the command could only refuse.
public enum FileCommand: CaseIterable, Sendable {
    case copy, move, delete, edit, rename, multiRename, newFolder, newFile, pack

    /// Whether the command can work with the active panel showing `active` and the other one `other`.
    /// Archives are read-only: nothing in one is added, changed or deleted. Search results are a list
    /// of files, not a folder: nothing is copied to them or created in them. Packing works on this Mac only.
    public func applies(in active: URL, other: URL) -> Bool {
        func isFolder(_ url: URL) -> Bool { !url.isArchive && !url.isSearch }
        switch self {
        case .copy: return isFolder(other)
        case .move: return isFolder(other) && !active.isArchive
        case .delete, .edit, .rename: return !active.isArchive
        case .multiRename, .newFolder, .newFile: return isFolder(active)
        case .pack: return isFolder(active) && isFolder(other) && !active.isRemote && !other.isRemote
        }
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
