import Foundation

/// The file commands that need somewhere to write. Menu validation asks here whether one applies to
/// what the panels show, so its menu item, and with it its key and its line in the command palette,
/// is switched off where the command could only refuse.
public enum FileCommand: CaseIterable, Sendable {
    case copy, copyInPlace, move, delete, edit, rename, multiRename, newFolder, pack

    /// Whether the command can work with the active panel showing `active` and the other one `other`.
    /// Archives are read-only: nothing in one is added, changed or deleted. Search results are a list
    /// of files, not a folder: nothing is copied to them or created in them, which also rules out a copy
    /// within the active panel (`copyInPlace`). Packing works on this Mac only.
    public func applies(in active: URL, other: URL) -> Bool {
        func isFolder(_ url: URL) -> Bool { !url.isArchive && !url.isSearch }
        switch self {
        case .copy: return isFolder(other)
        case .move: return isFolder(other) && !active.isArchive
        case .delete, .edit, .rename: return !active.isArchive
        case .copyInPlace, .multiRename, .newFolder: return isFolder(active)
        case .pack: return isFolder(active) && isFolder(other) && !active.isRemote && !other.isRemote
        }
    }
}

/// ⇧F5 copies within the folder the active panel shows: one file under a new name, several into a subfolder.
public enum CopyInPlace {
    /// The name the dialog proposes for a copy of `item` next to it: "name (2).ext", or the next number
    /// that none of `siblings` (the names in its folder) has. `baseLength` is the part in front of the
    /// extension, in UTF-16 units, for selecting it in the dialog.
    public static func proposal(for item: FileItem, siblings: [String]) -> (name: String, baseLength: Int) {
        let name = Transfers.freeName(for: item.name, isDirectory: item.isDirectory, taken: Set(siblings))
        let suffix = item.fileExtension.isEmpty ? 0 : item.fileExtension.utf16.count + 1
        return (name, name.utf16.count - suffix)
    }

    /// What the answer `input` of the dialog means for `sources` in `folder`, whose entries are `siblings`.
    /// - Several files go into the folder that was typed, made if missing (`intoFolder` is false: the
    ///   transfer makes it). One file is copied under the name that was typed.
    /// - One file with an answer ending in "/" goes into that folder too, which is made for it (`intoFolder`).
    /// - The name of the file itself, in whatever spelling its volume takes for it, keeps both: the copy
    ///   gets the free name the dialog would have proposed. A folder would otherwise be copied into itself.
    public static func destination(for input: String, sources: [URL], isDirectory: Bool, in folder: URL,
                                   siblings: [String]) -> (target: URL, intoFolder: Bool) {
        let target = Location.parse(input, relativeTo: folder)
        guard sources.count == 1 else { return (target, false) }
        if input.utf8.last == UInt8(ascii: "/") { return (target, true) }
        guard Transfers.isSelf(sources[0], target), let parent = sources[0].parentDirectory else { return (target, false) }
        let name = Transfers.freeName(for: sources[0].lastPathComponent, isDirectory: isDirectory, taken: Set(siblings))
        return (parent.child(name), false)
    }

    /// The entry of `folder` that `target` is or lies below, for putting the cursor on it afterwards:
    /// the new copy itself, or the first folder on the way to it. Nil when the target is somewhere else.
    public static func entry(of folder: URL, holding target: URL) -> String? {
        guard target.isSameMachine(as: folder) else { return nil }
        let base = Transfers.path(folder), path = Transfers.path(target)
        // By byte: "/" and a combining mark after it are one Character, which hasPrefix would not match.
        let prefix = (base.utf8.last == UInt8(ascii: "/") ? base : base + "/").utf8
        guard path.utf8.starts(with: prefix) else { return nil }
        return path.utf8.dropFirst(prefix.count).split(separator: UInt8(ascii: "/")).first.map { String(Substring($0)) }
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
