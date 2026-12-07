import AppKit
import TotalishCore

// MARK: - Compare (⇧F2) and synchronize (⌃S) the folders of the two panels

extension MainWindowController {
    /// Two folders can be compared when neither is the other one or lies inside it, and no comparison
    /// is under way.
    var canCompareFolders: Bool {
        comparison == nil && DirectoryCompare.canCompare(left.directory, right.directory)
    }

    /// ⇧F2: marks, in each panel, the entries the other panel lacks or has in an older or different
    /// version. Works on the panels' listings, without looking into folders. What a quick filter hides
    /// is compared too, so that it doesn't look missing in the other panel, but only shown rows are marked.
    @objc func compareFolders(_ sender: Any?) {
        guard canCompareFolders else { return NSSound.beep() }
        do {
            let entries = try DirectoryCompare.compare(left: left.allItems, in: left.directory,
                                                       right: right.allItems, in: right.directory)
            let marked = [
                left.setMarks(Set(entries.filter { $0.difference != .onlyRight && $0.difference != .newerRight }
                                      .compactMap(\.left?.url))),
                right.setMarks(Set(entries.filter { $0.difference != .onlyLeft && $0.difference != .newerLeft }
                                       .compactMap(\.right?.url))),
            ]
            if entries.isEmpty {
                inform("No differences", "The two panels list the same names, with the same sizes and dates. "
                    + "Folders were not looked into: Synchronize Folders (⌃S) compares what they hold.")
            } else if !marked.contains(true) {
                inform("Nothing to mark", "The panels differ only in entries that the quick filter hides.")
            }
        } catch {
            showError(error.localizedDescription)
        }
    }

    /// ⌃S: compares the two folders with everything below them, shows what would be copied where,
    /// and carries out what is left of that as one transfer in the queue.
    @objc func synchronizeFolders(_ sender: Any?) {
        guard canCompareFolders else { return NSSound.beep() }
        let leftRoot = left.directory, rightRoot = right.directory, includeHidden = left.showHidden
        let names = "\(leftRoot.displayPath) and \(rightRoot.displayPath)"
        let activity = beginActivity("Comparing \(names) … (⌘. cancels)")
        let started = Date()
        let work = Task.detached {
            Result { try DirectoryCompare.compare(leftRoot, rightRoot, includeHidden: includeHidden) }
        }
        comparison = work
        Task {
            let compared = await work.value
            comparison = nil
            endActivity(activity)
            guard !work.isCancelled else { return }
            switch compared {
            case .failure(let error):
                showError(error.localizedDescription)
            case .success(let entries):
                guard !entries.isEmpty else { return inform("No differences", "\(names) hold the same files.") }
                guard let plan = SyncDialog.run(entries, left: leftRoot, right: rightRoot), !plan.isEmpty else { return }
                if !plan.deletes.isEmpty {
                    let what = plan.deletes.count == 1 ? "\"\(plan.deletes[0].item.name)\"" : "\(plan.deletes.count) entries"
                    guard Dialogs.confirm(title: "Delete \(what)?", message: SyncDialog.deleteNote(leftRoot, rightRoot),
                                          confirm: "Delete", destructive: true) else { return }
                }
                enqueue(title: "Synchronizing \(names) …") {
                    DirectoryCompare.perform(plan, compared: started, progress: $0)
                }
            }
        }
    }

    /// ⌘. stops the comparison under way, which ends at its next folder; false when there is none.
    func cancelComparison() -> Bool {
        comparison?.cancel()
        return comparison != nil
    }

    private func inform(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}

// MARK: - Synchronize dialog

/// The synchronize preview: every difference with what will happen to it. Nothing is changed before
/// Synchronize is pressed; until then each entry's direction can be set by hand.
@MainActor
final class SyncDialog: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private typealias Action = DirectoryCompare.Action

    private let entries: [DirectoryCompare.Entry]
    private var actions: [DirectoryCompare.Action]
    private let deleteNote: String

    private let alert = NSAlert()
    private let mode = NSPopUpButton()
    private let table = SyncTableView()
    private let status = NSTextField(labelWithString: "")
    private static let choices: [(title: String, action: DirectoryCompare.Action)] = [
        ("→ Copy to Right", .copyToRight), ("← Copy to Left", .copyToLeft), ("Skip", .skip), ("Delete", .delete),
    ]

    /// Shows the differences between `left` and `right`. Returns what to do, or nil when cancelled.
    static func run(_ entries: [DirectoryCompare.Entry], left: URL, right: URL) -> DirectoryCompare.Plan? {
        let dialog = SyncDialog(entries, left: left, right: right)
        guard dialog.alert.runModal() == .alertFirstButtonReturn else { return nil }
        return DirectoryCompare.plan(entries, actions: dialog.actions)
    }

    /// Where deleted entries go: only this Mac has a Trash.
    static func deleteNote(_ left: URL, _ right: URL) -> String {
        let hosts = Set([left, right].compactMap { $0.isRemote ? $0.host : nil }).sorted()
        if hosts.isEmpty { return "Deleted entries are moved to the Trash." }
        let permanent = "Entries deleted on \(hosts.joined(separator: " and ")) are gone for good: there is no Trash."
        return hosts.count == 2 || (left.isRemote && right.isRemote)
            ? permanent : permanent + " Entries deleted on this Mac are moved to the Trash."
    }

    private init(_ entries: [DirectoryCompare.Entry], left: URL, right: URL) {
        self.entries = entries
        actions = entries.map { $0.defaultAction(.both) }
        deleteNote = Self.deleteNote(left, right)
        super.init()

        alert.messageText = "Synchronize folders"
        alert.informativeText = "Left:  \(left.displayPath)\nRight: \(right.displayPath)"
        alert.addButton(withTitle: "Synchronize")
        alert.addButton(withTitle: "Cancel")

        mode.addItems(withTitles: ["Both ways", "Left → Right", "Right → Left"])
        mode.target = self
        mode.action = #selector(modeChanged(_:))
        let buttons = Self.choices.indices.map { index in
            let button = NSButton(title: Self.choices[index].title, target: self, action: #selector(choose(_:)))
            button.tag = index
            return button
        }
        let controls = NSStackView(views: [NSTextField(labelWithString: "Direction:"), mode,
                                           NSTextField(labelWithString: "   Selected entries:")] + buttons)
        controls.spacing = 6

        let columns: [(String, String, CGFloat)] = [
            ("path", "Name", 250), ("left", "Left", 190), ("action", "", 60), ("right", "Right", 190),
            ("difference", "Difference", 150),
        ]
        for (id, title, width) in columns {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        table.style = .plain
        table.rowHeight = 20
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        table.onAction = { [weak self] in self?.set($0) }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let hint = NSTextField(labelWithString: "In the list: → and ← set the direction, Space skips, Backspace deletes. "
            + "Nothing is deleted unless you choose it.")
        hint.font = Theme.smallFont
        hint.textColor = .secondaryLabelColor
        status.font = Theme.smallFont
        status.lineBreakMode = .byTruncatingTail

        let stack = NSStackView(views: [controls, scroll, hint, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        NSLayoutConstraint.activate([
            stack.widthAnchor.constraint(equalToConstant: 880),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 320),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        stack.frame.size = stack.fittingSize
        alert.accessoryView = stack
        alert.window.initialFirstResponder = table
        alert.layout()
        table.selectRowIndexes([0], byExtendingSelection: false)
        update()
    }

    /// Another direction starts over from its defaults.
    @objc private func modeChanged(_ sender: Any?) {
        let mode = DirectoryCompare.Mode.allCases[self.mode.indexOfSelectedItem]
        actions = entries.map { $0.defaultAction(mode) }
        update()
    }

    @objc private func choose(_ sender: NSButton) { set(Self.choices[sender.tag].action) }

    /// Applies `action` to the selected entries it makes sense for.
    private func set(_ action: DirectoryCompare.Action) {
        let rows = table.selectedRowIndexes.filter { entries[$0].allows(action) }
        guard !rows.isEmpty else { return NSSound.beep() }
        for row in rows { actions[row] = action }
        update()
    }

    /// Redraws the list and sums up what Synchronize would do.
    private func update() {
        let selection = table.selectedRowIndexes
        table.reloadData()
        table.selectRowIndexes(selection, byExtendingSelection: false)

        let plan = DirectoryCompare.plan(entries, actions: actions)
        func bytes(_ action: DirectoryCompare.Action) -> String {
            let total = zip(entries, actions).filter { $1 == action }
                .reduce(Int64(0)) { $0 + (action == .copyToRight ? $1.0.leftSize : $1.0.rightSize) }
            return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
        }
        func count(_ action: DirectoryCompare.Action) -> Int { actions.filter { $0 == action }.count }
        var text = "\(count(.copyToRight)) to copy → (\(bytes(.copyToRight))), "
            + "\(count(.copyToLeft)) to copy ← (\(bytes(.copyToLeft))), "
            + "\(plan.deletes.count) to delete, \(count(.skip)) skipped."
        if !plan.deletes.isEmpty { text += " " + deleteNote }
        status.stringValue = text
        status.textColor = plan.deletes.isEmpty ? .secondaryLabelColor : .systemRed
        alert.buttons[0].isEnabled = !plan.isEmpty
    }

    // MARK: - Preview table

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier else { return nil }
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? makeCell(id)
        let entry = entries[row], action = actions[row]
        let field = cell.textField!
        switch id.rawValue {
        case "path": field.stringValue = entry.path + ((entry.left ?? entry.right)?.isDirectory == true ? "/" : "")
        case "left": field.stringValue = Self.describe(entry.left, size: entry.leftSize)
        case "right": field.stringValue = Self.describe(entry.right, size: entry.rightSize)
        case "action":
            switch action {
            case .copyToRight: field.stringValue = "→"
            case .copyToLeft: field.stringValue = "←"
            case .skip: field.stringValue = "skip"
            case .delete: field.stringValue = "delete"
            }
        default:
            switch entry.difference {
            case .onlyLeft: field.stringValue = "only left"
            case .onlyRight: field.stringValue = "only right"
            case .newerLeft: field.stringValue = "left is newer"
            case .newerRight: field.stringValue = "right is newer"
            case .different: field.stringValue = entry.allows(.copyToRight) ? "different size" : "file / folder"
            }
        }
        field.alignment = id.rawValue == "action" ? .center : .left
        field.textColor = action == .delete ? .systemRed : action == .skip ? .secondaryLabelColor : .labelColor
        return cell
    }

    private static func describe(_ item: FileItem?, size: Int64) -> String {
        guard let item else { return "" }
        let size = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        guard !item.isDirectory else { return "folder, \(size)" }
        guard let modified = item.modified else { return size }
        return "\(size), \(modified.formatted(date: .numeric, time: item.isDateOnly ? .omitted : .shortened))"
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

/// The preview list: → and ← choose a direction for the selected entries, Space skips them, ⌫ deletes.
private final class SyncTableView: NSTableView {
    var onAction: ((DirectoryCompare.Action) -> Void)?

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.function, .numericPad])
        switch (event.keyCode, mods) {
        case (124, []): onAction?(.copyToRight) // →
        case (123, []): onAction?(.copyToLeft)  // ←
        case (49, []): onAction?(.skip)         // Space
        case (51, []): onAction?(.delete)       // Backspace
        default: super.keyDown(with: event)
        }
    }
}
