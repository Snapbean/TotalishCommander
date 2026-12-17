import AppKit
import TotalishCore

// MARK: - Copying within the active panel's folder (⇧F5)

extension MainWindowController {
    /// ⇧F5: copy the file under the cursor under a new name next to it, or the marked files into a
    /// folder below the one the panel shows. From the dialog on it is F5: the same questions about
    /// existing files, the same queue.
    @objc func copyInPlace(_ sender: Any?) {
        let sources = active.selectedSources
        guard !sources.isEmpty else { return NSSound.beep() }
        if refusesChange(in: active) || refusesResults(in: active) { return }
        let input: String?
        if sources.count == 1, let item = active.items.first(where: { $0.url == sources[0] }) {
            let proposal = copyInPlaceProposal(for: item)
            input = Dialogs.prompt(title: "Copy \"\(item.name)\" as:", value: proposal.name,
                                   selection: NSRange(location: 0, length: proposal.baseLength), confirm: "Copy")
        } else {
            input = Dialogs.prompt(title: "Copy \(sources.count) items to a folder in \(active.directory.displayPath):",
                                   value: "", confirm: "Copy")
        }
        guard let input else { return }
        copyInPlace(sources, to: input, from: origin)
    }

    /// The new name ⇧F5 proposes for `item`. Names the quick filter hides are taken too.
    func copyInPlaceProposal(for item: FileItem) -> (name: String, baseLength: Int) {
        CopyInPlace.proposal(for: item, siblings: active.allItems.map(\.name))
    }

    /// Copies `sources` to what was typed in the ⇧F5 dialog, read in the folder of the tab it was started
    /// in: a new name for one file, a folder (made if missing) for several. The cursor ends on the copy,
    /// or on the folder it went to.
    func copyInPlace(_ sources: [URL], to input: String, from origin: Origin) {
        guard !input.isEmpty, let folder = origin.active?.directory else { return }
        let target = Location.parse(input, relativeTo: folder)
        transfer(.copy, sources, to: target, from: origin,
                 focus: CopyInPlace.entry(of: folder, holding: target).map { ($0, folder) })
    }
}
