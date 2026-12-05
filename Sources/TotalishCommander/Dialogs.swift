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

    /// Returns the chosen policy, or nil when the user cancels.
    static func askOverwrite(_ conflicts: [URL]) -> ConflictPolicy? {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = conflicts.count == 1
            ? "\"\(conflicts[0].lastPathComponent)\" already exists."
            : "\(conflicts.count) files already exist."
        let names = conflicts.prefix(8).map(\.lastPathComponent).joined(separator: "\n")
        alert.informativeText = names + (conflicts.count > 8 ? "\n…" : "")
        alert.addButton(withTitle: "Overwrite")
        alert.addButton(withTitle: "Skip Existing")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .overwrite
        case .alertSecondButtonReturn: return .skip
        default: return nil
        }
    }
}
