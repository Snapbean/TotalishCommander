import AppKit
import TotalishCore

// MARK: - Drag and drop (F5 / F6 with the mouse)

extension NSPasteboard.PasteboardType {
    /// On every file dragged out of a panel. A drop inside the app asks the panel for the files
    /// (`PanelController.dragged`): those on a remote machine or in an archive have no file URL to offer.
    static let panelFile = NSPasteboard.PasteboardType("dev.totalish.commander.panel-file")
}

extension PanelController {
    /// Files can be dragged out to other apps, which get copies, and dropped in from them.
    func enableDragAndDrop() {
        table.registerForDraggedTypes([.fileURL, .panelFile])
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
    }

    /// What a drag that starts on `row` carries: the marked files, or that row's when none is marked. Never "..".
    func dragSources(at row: Int) -> [URL] {
        guard items.indices.contains(row), !items[row].isParentLink else { return [] }
        return FileDrop.sources(marked: items.filter { marked.contains($0.url) }.map(\.url), dragged: items[row].url)
    }

    /// What ⌘C puts on the pasteboard: the files F5 would copy, when they are on this Mac's disk. Files on a
    /// remote machine or in an archive have no file URL another app could paste, so ⌘C is off there.
    var pasteboardSources: [URL] {
        let sources = selectedSources
        return sources.allSatisfy(\.isFileURL) ? sources : []
    }

    /// What ⌘V copies into the folder the panel shows: the files on `pasteboard`, as a drop from another app
    /// would bring them. None where such a drop is refused: inside an archive, in search results, under a sheet.
    func pastedSources(from pasteboard: NSPasteboard) -> [URL] {
        guard view.window?.attachedSheet == nil, FileDrop.allows(move: false, from: nil, to: directory) else { return [] }
        return pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    /// One pasteboard item per file. Other apps see the files on this Mac's disk, as file URLs.
    static func pasteboardItem(for url: URL) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .panelFile)
        if url.isFileURL { item.setString(url.absoluteString, forType: .fileURL) }
        return item
    }

    static func write(_ sources: [URL], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        pasteboard.writeObjects(sources.map(pasteboardItem))
    }

    /// Where a drop on `row` goes: into the folder of that row when it is `on` one, otherwise into the
    /// folder the panel shows, for which the whole list is the target (row -1).
    func dropTarget(row: Int, on: Bool) -> (row: Int, destination: URL) {
        if on, items.indices.contains(row), items[row].isDirectory, !items[row].isParentLink,
           items[row].url.needsLocalCopy
            || !NSWorkspace.shared.isFilePackage(atPath: items[row].url.resolvingSymlinksInPath().path) {
            return (row, items[row].url)
        }
        return (-1, directory)
    }

    /// How a copy, or a move, is answered to a drag that allows the operations in `mask`; nil when it allows none that fits.
    static func operation(move: Bool, allowed mask: NSDragOperation) -> NSDragOperation? {
        // Holding ⌘ leaves "generic" of what the dragging app allows: for files that is a move, as in Finder.
        let wanted: [NSDragOperation] = move ? [.move, .generic] : [.copy]
        return wanted.first { mask.contains($0) }
    }

    private struct Drop {
        let sources: [URL]
        let source: PanelController?
        let target: (row: Int, destination: URL)
        let move: Bool
        let operation: NSDragOperation
    }

    /// The drop that `info` would be on `row`; nil when it is refused: where F5 / F6 would be, within
    /// one panel, and under a sheet.
    private func drop(_ info: NSDraggingInfo, row: Int, on: Bool) -> Drop? {
        let source = (info.draggingSource as? FileTableView)?.dataSource as? PanelController
        guard source !== self, view.window?.attachedSheet == nil else { return nil }
        let sources = source?.dragged ?? info.draggingPasteboard
            .readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let move = NSEvent.modifierFlags.contains(.command)
        guard !sources.isEmpty, FileDrop.allows(move: move, from: source?.directory, to: directory),
              let operation = Self.operation(move: move, allowed: info.draggingSourceOperationMask) else { return nil }
        return Drop(sources: sources, source: source, target: dropTarget(row: row, on: on), move: move, operation: operation)
    }

    // MARK: NSTableViewDataSource

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        dragSources(at: row).isEmpty ? nil : Self.pasteboardItem(for: items[row].url)
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
                   forRowIndexes rowIndexes: IndexSet) {
        dragged = rowIndexes.first.map(dragSources(at:)) ?? []
        // The table offers the row that is dragged; with marks, the marked files go instead.
        if dragged != rowIndexes.map({ items[$0].url }) { Self.write(dragged, to: session.draggingPasteboard) }
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
                   operation: NSDragOperation) {
        dragged = []
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard let drop = drop(info, row: row, on: dropOperation == .on) else { return [] }
        tableView.setDropRow(drop.target.row, dropOperation: .on)
        return drop.operation
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard let drop = drop(info, row: row, on: dropOperation == .on) else { return false }
        if drop.source == nil { NSApp.activate() } // from another app: the questions about existing files are asked here
        delegate?.panel(self, dropped: drop.sources, from: drop.source, into: drop.target.destination, move: drop.move)
        return true
    }
}

extension MainWindowController {
    /// A drop is a copy or move without the dialog that asks where to: from here on it is F5 / F6.
    /// `source` is the panel the files were dragged out of, none when they come from another app.
    func panel(_ panel: PanelController, dropped sources: [URL], from source: PanelController?, into destination: URL,
               move: Bool) {
        transfer(move ? .move : .copy, sources, to: destination, from: Origin(active: source, other: panel))
    }
}
