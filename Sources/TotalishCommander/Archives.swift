import AppKit
import TotalishCore

// MARK: - Archives (Return browses one, ⌥F5 packs a new one)

extension MainWindowController {
    /// Says why and returns true when `panel` shows the inside of an archive that a command cannot change.
    /// Only a zip is changed, and only by the commands that say so (`zip`): files are copied or moved
    /// into it, entries deleted and folders created. Every other archive is read-only.
    func refusesChange(in panel: PanelController, zip: Bool = false) -> Bool {
        guard panel.directory.isArchive else { return false }
        let name = panel.directory.archiveFile.lastPathComponent
        if panel.directory.isReadOnlyArchive {
            showError("\(name) is an archive, and only zip archives can be changed.\n"
                      + "Files can be copied out of it (F5), but nothing in it can be added, changed or deleted.")
        } else if zip {
            return false
        } else {
            showError("\(name) is an archive. Files can be copied or moved into it from the other panel (F5 / F6) "
                      + "and copied out of it (F5), entries deleted (F8) and folders created (F7).\n"
                      + "Nothing in it can be edited or renamed, nothing is moved out of it, "
                      + "and Pack… works between folders.")
        }
        return true
    }

    /// F8 inside a zip archive: asked once, like any delete. There is no Trash for an entry of an archive.
    func deleteEntries(_ sources: [URL], _ what: String) {
        let file = active.directory.archiveFile
        guard Dialogs.confirm(title: "Permanently delete \(what) from \(file.lastPathComponent)?",
                              message: "An archive has no Trash: what is deleted is gone from it. This can't be undone.",
                              confirm: "Delete", destructive: true) else { return }
        let near = FileCommand.cursor(afterDeleting: Set(sources), from: active.items)
        enqueue(title: "Deleting \(what) from \(file.path) …", focus: near) { progress in
            Transfers.delete(sources, progress: progress)
        }
    }

    /// ⌥F5: pack the marked files (or the file under the cursor) into a new zip archive in the other panel.
    @objc func packFiles(_ sender: Any?) {
        let sources = active.selectedSources
        guard !sources.isEmpty else { return NSSound.beep() }
        if refusesChange(in: active) || refusesChange(in: inactive) { return }
        if refusesResults(in: active) || refusesResults(in: inactive) { return }
        let local = "Packing works on this Mac only: both panels must show a local folder."
        guard !active.directory.isRemote, !inactive.directory.isRemote else { return showError(local) }

        // Named after the single file or folder, or after the folder the marked files are in.
        let name = sources.count == 1
            ? active.items.first { $0.url == sources[0] }?.baseName ?? sources[0].lastPathComponent
            : active.directory.lastPathComponent
        let what = sources.count == 1 ? "\"\(sources[0].lastPathComponent)\"" : "\(sources.count) items"
        guard let input = Dialogs.prompt(title: "Pack \(what) into:",
                                         value: inactive.directory.displayPath + "/" + name + ".zip", confirm: "Pack"),
              !input.isEmpty else { return }
        let typed = Location.parse(input, relativeTo: inactive.directory)
        guard !typed.isRemote else { return showError(local) }
        let target = Archive.zipTarget(typed)
        var isFolder: ObjCBool = false
        let replacing = FileManager.default.fileExists(atPath: target.path, isDirectory: &isFolder)
        if isFolder.boolValue {
            return showError("\(target.path) is a folder, and a folder is not replaced by an archive.\nChoose another name.")
        }
        if replacing {
            guard Dialogs.confirm(title: "Replace \"\(target.lastPathComponent)\"?",
                                  message: "\(target.path) already exists. Pack… writes a new archive: "
                                      + "it takes the place of this one.",
                                  confirm: "Replace", destructive: true) else { return }
        }
        enqueue(title: "Packing \(what) into \(target.displayPath) …") { [target] progress in
            Archive.pack(sources, to: target, replacing: replacing, progress: progress)
        }
    }
}
