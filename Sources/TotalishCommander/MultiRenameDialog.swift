import AppKit
import TotalishCore

/// The multi-rename dialog: a rule on top, a live old → new preview below.
/// Conflicts are shown in red and keep the Rename button disabled.
@MainActor
final class MultiRenameDialog: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let items: [FileItem]
    /// Every name the panel shows, to spot new names that are already taken.
    private let existing: [String]
    private var renames: [Rename] = []
    private var problems: [MultiRename.Problem?] = []

    private let alert = NSAlert()
    private let pattern = NSTextField(string: RenameRule().pattern)
    private let counterStart = NSTextField(string: "1")
    private let counterStep = NSTextField(string: "1")
    private let counterDigits = NSTextField(string: "1")
    private let search = NSTextField(string: "")
    private let replacement = NSTextField(string: "")
    private let regex = NSButton(checkboxWithTitle: "Regex", target: nil, action: nil)
    private let letterCase = NSPopUpButton()
    private let table = NSTableView()
    private let status = NSTextField(labelWithString: "")

    /// Asks how to rename `items`. Returns the renames that change a name, or nil when cancelled.
    static func run(items: [FileItem], existing: [String]) -> [Rename]? {
        let dialog = MultiRenameDialog(items: items, existing: existing)
        guard dialog.alert.runModal() == .alertFirstButtonReturn else { return nil }
        return dialog.renames.filter { $0.from != $0.to }
    }

    private init(items: [FileItem], existing: [String]) {
        self.items = items
        self.existing = existing
        super.init()

        alert.messageText = items.count == 1 ? "Rename \"\(items[0].name)\"" : "Rename \(items.count) items"
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")

        for field in [pattern, counterStart, counterStep, counterDigits, search, replacement] {
            field.font = Theme.font
            field.delegate = self
        }
        for field in [counterStart, counterStep, counterDigits] {
            field.widthAnchor.constraint(equalToConstant: 56).isActive = true
        }
        regex.target = self
        regex.action = #selector(ruleChanged(_:))
        letterCase.addItems(withTitles: ["Unchanged", "lowercase", "UPPERCASE", "Title Case"])
        letterCase.target = self
        letterCase.action = #selector(ruleChanged(_:))

        let hint = NSTextField(labelWithString: "[N] name   [E] extension   [C] counter   [D] date modified")
        hint.font = Theme.smallFont
        hint.textColor = Theme.dimText
        func label(_ text: String) -> NSTextField { NSTextField(labelWithString: text) }
        func row(_ views: [NSView]) -> NSStackView {
            let stack = NSStackView(views: views)
            stack.spacing = 6
            return stack
        }
        let grid = NSGridView(views: [
            [label("Name:"), pattern],
            [NSGridCell.emptyContentView, hint],
            [label("Counter:"), row([label("start"), counterStart, label("step"), counterStep, label("digits"), counterDigits])],
            [label("Search:"), row([search, label("replace with"), replacement, regex])],
            [label("Case:"), letterCase],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 6
        search.widthAnchor.constraint(equalTo: replacement.widthAnchor).isActive = true

        for (id, title, width) in [("old", "Old name", 250.0), ("new", "New name", 250.0), ("problem", "Conflict", 160.0)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        table.style = .plain
        table.rowHeight = 20
        table.allowsEmptySelection = true
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        status.font = Theme.smallFont
        status.lineBreakMode = .byTruncatingTail

        let stack = NSStackView(views: [grid, scroll, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        NSLayoutConstraint.activate([
            stack.widthAnchor.constraint(equalToConstant: 700),
            grid.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 260),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        stack.frame.size = stack.fittingSize
        alert.accessoryView = stack
        alert.window.initialFirstResponder = pattern
        alert.layout()
        update()
    }

    func controlTextDidChange(_ notification: Notification) { update() }
    @objc private func ruleChanged(_ sender: Any?) { update() }

    private var rule: RenameRule {
        var rule = RenameRule()
        rule.pattern = pattern.stringValue
        rule.counterStart = Int(counterStart.stringValue) ?? 1
        rule.counterStep = Int(counterStep.stringValue) ?? 1
        rule.counterDigits = Int(counterDigits.stringValue) ?? 1
        rule.search = search.stringValue
        rule.replacement = replacement.stringValue
        rule.isRegex = regex.state == .on
        rule.letterCase = RenameRule.LetterCase.allCases[letterCase.indexOfSelectedItem]
        return rule
    }

    /// Recomputes the preview; Rename is only possible when something changes and nothing conflicts.
    private func update() {
        var message: String
        var blocked = true
        do {
            let names = try MultiRename.names(for: items, rule: rule)
            renames = zip(items, names).map { Rename(from: $0.name, to: $1) }
            problems = MultiRename.problems(in: renames, existing: existing)
            let conflicts = problems.compactMap { $0 }.count
            let changed = renames.filter { $0.from != $0.to }.count
            blocked = conflicts > 0
            message = blocked ? "\(conflicts) of \(items.count) names conflict. Change the rule to rename."
                              : "\(changed) of \(items.count) names change."
            alert.buttons[0].isEnabled = !blocked && changed > 0
        } catch {
            renames = items.map { Rename(from: $0.name, to: $0.name) }
            problems = renames.map { _ in nil }
            message = error.localizedDescription
            alert.buttons[0].isEnabled = false
        }
        status.stringValue = message
        status.textColor = blocked ? Theme.marked : Theme.dimText
        table.reloadData()
    }

    // MARK: - Preview table

    func numberOfRows(in tableView: NSTableView) -> Int { renames.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier else { return nil }
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? makeCell(id)
        let rename = renames[row], problem = problems[row]
        let field = cell.textField!
        switch id.rawValue {
        case "old": field.stringValue = rename.from
        case "new": field.stringValue = rename.to
        default: field.stringValue = problem?.text ?? ""
        }
        if problem != nil {
            field.textColor = Theme.marked
        } else {
            field.textColor = id.rawValue == "new" && rename.from == rename.to ? Theme.dimText : Theme.text
        }
        return cell
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let field = NSTextField(labelWithString: "")
        field.font = Theme.font
        field.lineBreakMode = .byTruncatingMiddle
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(field)
        cell.textField = field
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}
