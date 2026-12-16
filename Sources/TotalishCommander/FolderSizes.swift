import AppKit
import TotalishCore

// MARK: - Folder sizes (Space on a folder, ⌥⇧Return for all of them)

extension MainWindowController {
    /// The active panel's folders, without ".." and without what the quick filter hides. Without links to
    /// folders too: one may lead to a whole disk. Space measures one on its own.
    var visibleFolders: [URL] {
        active.items.filter { $0.isDirectory && !$0.isParentLink && !$0.isSymlink }.map(\.url)
    }

    /// ⌥⇧Return: calculate the size of every folder shown in the active panel.
    @objc func calculateFolderSizes(_ sender: Any?) {
        guard !visibleFolders.isEmpty else { return NSSound.beep() }
        active.calculateSizes(of: visibleFolders, alert: true)
    }

    var isCalculatingFolderSizes: Bool { (leftSide.tabs + rightSide.tabs).contains(where: \.isSizing) }

    /// ⌘. goes to the size calculations first: stops those of both panels, in every tab.
    func cancelFolderSizes() -> Bool {
        let cancelled = (leftSide.tabs + rightSide.tabs).map { $0.cancelSizing() }
        return cancelled.contains(true)
    }
}
