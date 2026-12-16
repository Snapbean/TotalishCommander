import AppKit
import TotalishCore

// MARK: - Command palette (⌘K)

extension MainWindowController {
    @objc func showCommandPalette(_ sender: Any?) {
        guard let window, let menu = NSApp.mainMenu else { return }
        CommandPalette.show(on: window, commands: PaletteCommand.all(in: menu))
    }
}

/// One main-menu action as the command palette lists it.
struct PaletteCommand {
    let title: String
    /// Where the action lives in the menu bar, e.g. "View › Appearance".
    let menu: String
    let shortcut: String
    let enabled: Bool
    let item: NSMenuItem
    /// Who runs the action: resolved before the palette takes the keyboard focus away from the panel.
    let target: Any?

    /// Every action of `menu` and its submenus, in menu order. Nothing is listed by hand: titles and
    /// enabled states are what menu validation makes of them right now, so call this while the
    /// panel still has the focus.
    @MainActor
    static func all(in menu: NSMenu, path: [String] = []) -> [PaletteCommand] {
        menu.update() // runs menu validation
        return menu.items.flatMap { item -> [PaletteCommand] in
            if let submenu = item.submenu { return all(in: submenu, path: path + [item.title]) }
            guard let action = item.action, !item.isHidden,
                  action != #selector(MainWindowController.showCommandPalette(_:)) else { return [] }
            let flags = item.keyEquivalentModifierMask
            var modifiers: KeyShortcut.Modifiers = []
            if flags.contains(.control) { modifiers.insert(.control) }
            if flags.contains(.option) { modifiers.insert(.option) }
            if flags.contains(.command) { modifiers.insert(.command) }
            if flags.contains(.shift) { modifiers.insert(.shift) }
            if flags.contains(.function) { modifiers.insert(.function) }
            return [PaletteCommand(title: item.title, menu: path.joined(separator: " › "),
                                   shortcut: KeyShortcut.symbols(key: item.keyEquivalent, modifiers: modifiers),
                                   enabled: item.isEnabled, item: item,
                                   target: NSApp.target(forAction: action, to: item.target, from: item))]
        }
    }

    /// Runs the action like its menu item would. One that menu validation switched off is not run:
    /// the guards for the find window, archives and search results are there. False when nothing ran.
    @MainActor
    @discardableResult
    func run() -> Bool {
        guard enabled, let action = item.action else { return false }
        return NSApp.sendAction(action, to: target, from: item)
    }
}

/// ⌘K: every menu action in a sheet that looks like `LocationPicker`: type to filter (fuzzy),
/// ↑/↓ to move, Return to run, Esc to cancel.
@MainActor
final class CommandPalette: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private static var current: CommandPalette? // keeps the palette alive while its sheet is up

    private let all: [PaletteCommand]
    private var shown: [PaletteCommand]
    private let sheet = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 380),
                                styleMask: [.titled], backing: .buffered, defer: false)
    private let search = NSSearchField()
    private let table = NSTableView()

    static func show(on window: NSWindow, commands: [PaletteCommand]) {
        let palette = CommandPalette(commands: commands)
        current = palette
        window.beginSheet(palette.sheet)
        palette.sheet.makeFirstResponder(palette.search)
    }

    private init(commands: [PaletteCommand]) {
        all = commands
        shown = commands
        super.init()
        buildUI()
        selectInitialRow()
    }

    private func buildUI() {
        let label = NSTextField(labelWithString: "Command palette")
        label.font = Theme.boldFont
        label.textColor = Theme.text

        search.placeholderString = "Type to find a command"
        search.font = Theme.font
        search.delegate = self
        search.sendsSearchStringImmediately = true

        let col = NSTableColumn(identifier: .init("command"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.style = .plain
        table.rowHeight = 22
        table.backgroundColor = Theme.panelBackground
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(pick)
        table.refusesFirstResponder = true // keep typing in the search field

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .lineBorder

        let content = NSView()
        sheet.backgroundColor = Theme.chrome
        for v in [label, search, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            label.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            search.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 8),
            search.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            search.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
        sheet.contentView = content
        table.reloadData()
    }

    // MARK: - Actions

    @objc private func pick() {
        let row = table.selectedRow
        guard shown.indices.contains(row), shown[row].enabled else { return NSSound.beep() }
        let command = shown[row]
        close()
        // Once the sheet is gone: many actions open a dialog or a sheet of their own.
        DispatchQueue.main.async { command.run() }
    }

    private func close() {
        sheet.sheetParent?.endSheet(sheet)
        Self.current = nil
    }

    private func move(by delta: Int) {
        guard !shown.isEmpty else { return }
        let row = min(max(table.selectedRow + delta, 0), shown.count - 1)
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private func selectInitialRow() {
        guard let row = FuzzyMatch.initialRow(query: search.stringValue, enabled: shown.map(\.enabled)) else { return }
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    // MARK: - Search field

    func controlTextDidChange(_ obj: Notification) {
        // Of equally good matches the ones that can be run come first: "tab" finds New Tab before the
        // system's Make Table, which only works in a text field.
        let ordered = search.stringValue.isEmpty ? all : all.filter(\.enabled) + all.filter { !$0.enabled }
        shown = FuzzyMatch.filter(ordered, query: search.stringValue) { "\($0.title) \($0.menu)" }
        table.reloadData()
        selectInitialRow()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): move(by: -1)
        case #selector(NSResponder.moveDown(_:)): move(by: 1)
        case #selector(NSResponder.insertNewline(_:)): pick()
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    // MARK: - Table

    private static let cellID = NSUserInterfaceItemIdentifier("command")

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let command = shown[row]
        let cell: FileCellView
        if let reused = tableView.makeView(withIdentifier: Self.cellID, owner: nil) as? FileCellView {
            cell = reused
        } else {
            cell = FileCellView()
            cell.identifier = Self.cellID
            let tf = NSTextField(labelWithString: "")
            tf.maximumNumberOfLines = 1
            tf.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(tf)
            cell.textField = tf
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        // Title and menu on the left, the shortcut at a right-aligned tab stop.
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: (tableColumn?.width ?? 480) - 16)]
        paragraph.lineBreakMode = .byTruncatingTail
        let text = NSMutableAttributedString(string: command.title, attributes: [.font: Theme.font])
        text.append(NSAttributedString(string: "   " + command.menu, attributes: [.font: Theme.smallFont]))
        text.append(NSAttributedString(string: "\t" + command.shortcut, attributes: [.font: Theme.font]))
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        cell.textField?.attributedStringValue = text
        cell.setStyle(dimmed: !command.enabled, marked: false, force: true)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { AlwaysActiveCursorRowView() }
}
