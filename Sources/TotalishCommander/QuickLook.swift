import AppKit
@preconcurrency import Quartz
import TotalishCore

/// F3: Quick Look the file under the cursor. The preview panel is ordered front without taking key
/// focus, so arrow keys keep moving the cursor and the preview follows it.
/// Remote files are downloaded first, files in an archive unpacked. While following the cursor only
/// remote files up to `autoDownloadLimit` are fetched automatically; a file in an archive is unpacked
/// by F3 only.
extension MainWindowController: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    private static let autoDownloadLimit: Int64 = 50 * 1024 * 1024

    private var previewItem: FileItem? {
        guard let item = active.cursorItem, !item.isParentLink else { return nil }
        return item
    }

    private var previewURL: URL? {
        guard let item = previewItem else { return nil }
        return item.url.needsLocalCopy ? cachedLocalCopy(of: item) : item.url
    }

    private var isQuickLookVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    /// For menu validation: F3 closes an open preview, or there is something to preview
    /// (not "..", and not a folder on a remote machine or in an archive, which is not copied here).
    var canToggleQuickLook: Bool {
        isQuickLookVisible || previewItem.map { !($0.url.needsLocalCopy && $0.isDirectory) } ?? false
    }

    @objc func toggleQuickLook(_ sender: Any?) {
        let unfetched = previewItem.flatMap { $0.url.needsLocalCopy && !$0.isDirectory && previewURL == nil ? $0 : nil }
        // F3 closes an open preview, except on a file in an archive that it has not unpacked: the
        // preview does not do that by itself as the cursor moves, so F3 is what shows the file.
        if isQuickLookVisible, unfetched?.url.isArchive != true {
            QLPreviewPanel.shared().orderOut(nil)
        } else if let item = unfetched {
            Task {
                do {
                    _ = try await localCopy(of: item)
                    showQuickLook()
                } catch {
                    showError("Cannot open \(item.url.displayPath):\n\(error.localizedDescription)")
                }
            }
        } else if previewURL != nil {
            showQuickLook()
        } else {
            NSSound.beep()
        }
    }

    private func showQuickLook() {
        let panel = QLPreviewPanel.shared()!
        panel.updateController() // re-resolve the controller from the key window's responder chain
        panel.reloadData()
        panel.orderFront(nil)
    }

    /// Escape closes the preview; without one it clears the active panel's quick filter.
    override func cancelOperation(_ sender: Any?) {
        if isQuickLookVisible { QLPreviewPanel.shared().orderOut(nil) } else { active.clearFilter() }
    }

    func panelCursorDidMove(_ panel: PanelController) {
        if panel === active { refreshQuickLook() }
    }

    func refreshQuickLook() {
        guard isQuickLookVisible else { return }
        QLPreviewPanel.shared().reloadData()
        // Not for files in an archive: each would be a pass over the whole archive that nothing can stop.
        guard let item = previewItem, item.url.isRemote, !item.isDirectory, previewURL == nil,
              item.size <= Self.autoDownloadLimit else { return }
        Task {
            _ = try? await localCopy(of: item)
            if previewItem == item { QLPreviewPanel.shared().reloadData() } // cursor may have moved on
        }
    }

    // MARK: - Panel control (found via the responder chain)

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    // Quartz declares these nonisolated, but AppKit always calls them on the main thread.
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }

    // MARK: - Data source & delegate

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewURL == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        previewURL as NSURL?
    }

    /// If the preview panel does get key focus (e.g. after clicking it), keep keys driving the file panel.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        active.table.keyDown(with: event)
        return true
    }
}
