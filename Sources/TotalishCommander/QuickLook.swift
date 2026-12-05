import AppKit
@preconcurrency import Quartz

/// F3: Quick Look the file under the cursor. The preview panel is ordered front without taking key
/// focus, so arrow keys keep moving the cursor and the preview follows it.
extension MainWindowController: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    private var previewURL: URL? {
        guard let item = active.cursorItem, !item.isParentLink else { return nil }
        return item.url
    }

    private var isQuickLookVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    @objc func toggleQuickLook(_ sender: Any?) {
        if isQuickLookVisible {
            QLPreviewPanel.shared().orderOut(nil)
        } else if previewURL != nil {
            let panel = QLPreviewPanel.shared()!
            panel.updateController() // re-resolve the controller from the key window's responder chain
            panel.orderFront(nil)
        } else {
            NSSound.beep()
        }
    }

    /// Escape closes the preview.
    override func cancelOperation(_ sender: Any?) {
        if isQuickLookVisible { QLPreviewPanel.shared().orderOut(nil) }
    }

    func panelCursorDidMove(_ panel: PanelController) {
        if panel === active { refreshQuickLook() }
    }

    func refreshQuickLook() {
        if isQuickLookVisible { QLPreviewPanel.shared().reloadData() }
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
