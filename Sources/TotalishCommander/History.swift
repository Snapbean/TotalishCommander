import AppKit
import TotalishCore

// MARK: - Back, Forward and the tab's history (⌘[ / ⌘] / ⌘Y)

extension MainWindowController {
    @objc func goBack(_ sender: Any?) { stepInHistory(-1) }
    @objc func goForward(_ sender: Any?) { stepInHistory(1) }

    private func stepInHistory(_ delta: Int) {
        if !active.stepInHistory(delta) { NSSound.beep() }
    }

    /// The folders the shown tab went through, as a menu at the active panel.
    @objc func showHistory(_ sender: Any?) {
        let view = active.view
        let top = view.isFlipped ? 30 : view.bounds.height - 30 // just below the path header
        historyMenu().popUp(positioning: nil, at: NSPoint(x: 8, y: top), in: view)
    }

    /// The history of the active panel's tab, newest first, with a check mark on the folder it shows.
    func historyMenu() -> NSMenu {
        let menu = NSMenu(title: "History")
        let history = active.history
        for (index, entry) in history.entries.enumerated().reversed() {
            let path = entry.location.displayPath
            let title = entry.location.isFileURL ? (path as NSString).abbreviatingWithTildeInPath : path
            let item = menu.addItem(withTitle: title, action: #selector(goToHistoryEntry(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = index == history.index ? .on : .off
        }
        return menu
    }

    /// Takes the active panel's tab to the chosen entry of its history; a locked tab opens it in a new tab.
    @objc func goToHistoryEntry(_ sender: NSMenuItem) {
        active.goToHistory(sender.tag)
    }

    /// Back and Forward need an entry to step to, the menu more than the folder that is shown.
    func validateHistory(_ menuItem: NSMenuItem) -> Bool {
        // Not under the go-to sheet: it was opened for the folder that is shown.
        guard window?.attachedSheet == nil else { return false }
        switch menuItem.action {
        // Counted from the folder a step under way leads to.
        case #selector(goBack(_:)): return active.history.index(stepping: -1, from: active.historyPosition) != nil
        case #selector(goForward(_:)): return active.history.index(stepping: 1, from: active.historyPosition) != nil
        case #selector(showHistory(_:)): return active.history.entries.count > 1
        default: return true
        }
    }
}
