import AppKit
import TotalishCore

// MARK: - Copy names / full paths (⌥⌘⇧C / ⌥⌘C)

extension PanelController {
    /// The files F5 would copy, as their names and paths are copied: in the folder the panel shows, as its
    /// header writes it (a folder reached through a link lists its files under their real paths). Search
    /// results are no folder: there each file is in its own.
    var namedSources: [URL] {
        let sources = selectedSources
        return directory.isSearch ? sources : sources.map { directory.child($0.lastPathComponent) }
    }

    /// Puts `text` of those files on `pasteboard`, as plain text only: the files themselves are ⌘C's to
    /// offer. False, with the pasteboard untouched, when there is no file to name.
    @discardableResult
    func copyText(_ text: ([URL]) -> String, to pasteboard: NSPasteboard) -> Bool {
        let sources = namedSources
        guard !sources.isEmpty else { return false }
        pasteboard.clearContents()
        pasteboard.setString(text(sources), forType: .string)
        return true
    }
}

extension MainWindowController {
    @objc func copyFullPaths(_ sender: Any?) {
        if !active.copyText(ClipboardText.paths(of:), to: .general) { NSSound.beep() }
    }

    @objc func copyNames(_ sender: Any?) {
        if !active.copyText(ClipboardText.names(of:), to: .general) { NSSound.beep() }
    }
}
