import AppKit
import TotalishCore

/// Modal, keyboard-first dialogs: Return confirms, Escape cancels.
@MainActor
enum Dialogs {
    static func prompt(title: String, value: String, selection: NSRange? = nil, confirm: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(string: value)
        field.font = Theme.font
        field.frame = NSRect(x: 0, y: 0, width: 460, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.layout()

        if let selection {
            // Select the base name (like Finder), after the field editor has been installed.
            DispatchQueue.main.async { field.currentEditor()?.selectedRange = selection }
        }
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func confirm(title: String, message: String = "", confirm: String, destructive: Bool = false) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        if destructive { alert.alertStyle = .critical }
        alert.addButton(withTitle: confirm).hasDestructiveAction = destructive
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Asks what to do with one existing file; `remaining` more conflicts follow, which "Apply to all"
    /// settles the same way. Returns nil when the user cancels the whole operation.
    static func askConflict(_ conflict: Conflict, remaining: Int) -> (policy: ConflictPolicy, applyToAll: Bool)? {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\"\(conflict.target.lastPathComponent)\" already exists in "
            + "\(conflict.target.parentDirectory?.displayPath ?? "/")."
        alert.informativeText = "Existing: \(describe(conflict.existing))\nNew: \(describe(conflict.source))"
        let policies: [(title: String, policy: ConflictPolicy)] = [
            ("Overwrite", .overwrite), ("Overwrite if Newer", .overwriteIfNewer), ("Skip", .skip),
            ("Rename (Keep Both)", .rename),
        ]
        for choice in policies { alert.addButton(withTitle: choice.title) }
        alert.addButton(withTitle: "Cancel")
        if remaining > 0 {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Apply to all (\(remaining) more)"
        }
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard policies.indices.contains(index) else { return nil }
        return (policies[index].policy, alert.suppressionButton?.state == .on)
    }

    private static func describe(_ item: FileItem) -> String {
        let size = item.isDirectory ? "folder" : ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
        guard let modified = item.modified else { return size }
        return "\(size), \(modified.formatted(date: .abbreviated, time: .shortened))"
    }
}
