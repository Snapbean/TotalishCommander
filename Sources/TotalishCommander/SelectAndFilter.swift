import AppKit
import TotalishCore

// MARK: - Commands (⌘S / ⌘D / ⌘I / ⌘F, or Num+ / Num− / Num* on a keyboard with a keypad)

extension MainWindowController {
    @objc func markByPattern(_ sender: Any?) { markByPattern(true) }
    @objc func unmarkByPattern(_ sender: Any?) { markByPattern(false) }
    @objc func invertMarks(_ sender: Any?) { active.invertMarks() }
    @objc func quickFilter(_ sender: Any?) { active.beginFilter() }
    @objc func clearFilter(_ sender: Any?) { active.clearFilter() }

    private func markByPattern(_ on: Bool) {
        let verb = on ? "Select" : "Deselect"
        guard let input = Dialogs.prompt(title: "\(verb) files matching:", value: "*", confirm: verb) else { return }
        if !active.mark(NamePattern(input), on) { NSSound.beep() }
    }
}

extension MainWindowController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        // Clear Filter needs a filter (or its field, while one is being typed).
        menuItem.action != #selector(clearFilter(_:)) || !active.filterField.isHidden
    }
}

// MARK: - Quick filter field

/// The quick filter's input at the bottom of a panel; visible exactly while that panel is filtered or
/// a filter is being typed.
final class FilterField: NSSearchField {
    override init(frame: NSRect) {
        super.init(frame: frame)
        font = Theme.font
        placeholderString = "Filter: text, or a pattern like *.jpg;*.png"
        focusRingType = .none
    }

    required init?(coder: NSCoder) { fatalError() }
}

extension PanelController: NSSearchFieldDelegate {
    /// ⌘F: start typing a filter, or go back to editing the current one.
    func beginFilter() {
        showFilterField(true)
        view.window?.makeKey() // a Quick Look panel that was clicked would otherwise keep the keyboard
        view.window?.makeFirstResponder(filterField)
    }

    /// Esc: remove the filter, if there is one.
    func clearFilter() {
        guard !filterField.isHidden else { return }
        closeFilterField()
        setFilter("")
    }

    func controlTextDidChange(_ obj: Notification) {
        setFilter(filterField.stringValue)
    }

    /// Leaving the field (Return, Tab, a click elsewhere) without a pattern in it puts it away.
    func controlTextDidEndEditing(_ obj: Notification) {
        guard !isFiltering else { return }
        filterField.stringValue = ""
        showFilterField(false)
        if !filter.isEmpty { setFilter("") }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            clearFilter()
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)),
             #selector(NSResponder.moveDown(_:)):
            // Back to the (still filtered) file list.
            view.window?.makeFirstResponder(table)
        default:
            return false
        }
        return true
    }
}
