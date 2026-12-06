import AppKit
import TotalishCore

// MARK: - Archives (Return browses one, ⌥F5 packs a new one)

extension MainWindowController {
    /// Archives are read-only. Says so and returns true when `panel` shows the inside of one,
    /// for the commands that would change what it shows.
    func refusesChange(in panel: PanelController) -> Bool {
        guard panel.directory.isArchive else { return false }
        showError("\(panel.directory.archiveFile.lastPathComponent) is an archive, and archives are read-only.\n"
                  + "Files can be copied out of it (F5), but nothing in it can be added, changed or deleted.")
        return true
    }

    /// ⌥F5: pack the marked files (or the file under the cursor) into a new archive in the other panel.
    @objc func packFiles(_ sender: Any?) {
        let sources = active.selectedSources
        guard !sources.isEmpty else { return NSSound.beep() }
        if refusesChange(in: active) || refusesChange(in: inactive) { return }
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
        var target = Location.parse(input, relativeTo: inactive.directory)
        guard !target.isRemote else { return showError(local) }
        // The name decides the format (.zip, .tar.gz, …); without one of those endings it is a zip.
        if !Archive.isArchive(target.lastPathComponent) { target.appendPathExtension("zip") }
        let replacing = FileManager.default.fileExists(atPath: target.path)
        if replacing {
            guard Dialogs.confirm(title: "Replace \"\(target.lastPathComponent)\"?",
                                  message: "\(target.path) already exists. Nothing can be added to an archive: "
                                      + "the new one takes its place.",
                                  confirm: "Replace", destructive: true) else { return }
        }
        enqueue(title: "Packing \(what) into \(target.displayPath) …") { [target] progress in
            Archive.pack(sources, to: target, replacing: replacing, progress: progress)
        }
    }
}
