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
        let single = sources.count == 1 ? active.items.first { $0.url == sources[0] } : nil
        if let item = single {
            let proposal = copyInPlaceProposal(for: item)
            input = Dialogs.prompt(title: "Copy \"\(item.name)\" as:", value: proposal.name,
                                   selection: NSRange(location: 0, length: proposal.baseLength), confirm: "Copy")
        } else {
            input = Dialogs.prompt(title: "Copy \(sources.count) items to a folder in \(active.directory.displayPath):",
                                   value: "", confirm: "Copy")
        }
        guard let input else { return }
        copyInPlace(sources, single: single, to: input, from: origin)
    }

    /// The new name ⇧F5 proposes for `item`. Names the quick filter hides are taken too.
    func copyInPlaceProposal(for item: FileItem) -> (name: String, baseLength: Int) {
        CopyInPlace.proposal(for: item, siblings: Self.names(in: active))
    }

    /// The names in the folder `panel` shows. On this Mac with the hidden files, shown or not; on a
    /// remote machine those of the listing, as asking again would take the network.
    private static func names(in panel: PanelController) -> [String] {
        let listed = panel.allItems.map(\.name)
        guard panel.directory.isFileURL else { return listed }
        return (try? FileManager.default.contentsOfDirectory(atPath: panel.directory.path)) ?? listed
    }

    /// Copies `sources` to what was typed in the ⇧F5 dialog, read in the folder of the tab it was started
    /// in (see `CopyInPlace.destination`). The cursor ends on the copy, or on the folder it went to.
    /// `single` is the one file or folder the dialog proposed a name for.
    func copyInPlace(_ sources: [URL], single: FileItem? = nil, to input: String, from origin: Origin) {
        guard !input.isEmpty, let panel = origin.active else { return }
        let folder = panel.directory
        let (target, intoFolder) = CopyInPlace.destination(for: input, sources: sources, isDirectory: single?.isDirectory ?? false,
                                                           in: folder, siblings: Self.names(in: panel))
        transfer(.copy, sources, to: target, from: origin,
                 focus: CopyInPlace.entry(of: folder, holding: target).map { ($0, folder) }, intoFolder: intoFolder)
    }
}
