import AppKit

struct PickerLocation {
    enum Target {
        case local(URL)
        case remote(host: String)
        /// Text to resolve like typed Go To input: a path or "host:/path".
        case path(String)
    }

    let title: String
    let detail: String
    let available: Bool
    /// nil for informational rows (e.g. "Tailscale unavailable").
    let target: Target?
}

/// TC-style drive menu as a sheet: type to filter, ↑/↓ to move, Return to open, Esc to cancel.
@MainActor
final class LocationPicker: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private static var current: LocationPicker? // keeps the picker alive while its sheet is up

    private let all: [PickerLocation]
    /// Produces the rows for a query; nil filters `all` by substring.
    private let results: ((String) -> [PickerLocation])?
    private var shown: [PickerLocation]
    private let completion: (PickerLocation) -> Void
    private let sheet = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 380),
                                styleMask: [.titled], backing: .buffered, defer: false)
    private let search = NSSearchField()
    private let table = NSTableView()

    @discardableResult
    static func show(on window: NSWindow, title: String, placeholder: String = "Type to filter",
                     locations: [PickerLocation], results: ((String) -> [PickerLocation])? = nil,
                     completion: @escaping (PickerLocation) -> Void) -> LocationPicker {
        let picker = LocationPicker(title: title, placeholder: placeholder, locations: locations, results: results,
                                    completion: completion)
        current = picker
        window.beginSheet(picker.sheet)
        picker.sheet.makeFirstResponder(picker.search)
        return picker
    }

    /// Re-runs the current query (e.g. once asynchronous locations like Tailscale peers arrive).
    func refresh() {
        guard Self.current === self else { return }
        // Found again by title and detail: visited folders are titled by their last name only, so
        // ~/a/src and ~/b/src share a title.
        let selected = table.selectedRow >= 0 && shown.indices.contains(table.selectedRow)
            ? (shown[table.selectedRow].title, shown[table.selectedRow].detail) : nil
        if let results {
            shown = results(search.stringValue)
        }
        table.reloadData()
        if let selected, let row = shown.firstIndex(where: { $0.title == selected.0 && $0.detail == selected.1 }) {
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row) // rows added above it (Tailscale machines) push it down
        } else {
            selectFirstAvailable()
        }
    }

    private init(title: String, placeholder: String, locations: [PickerLocation],
                 results: ((String) -> [PickerLocation])?, completion: @escaping (PickerLocation) -> Void) {
        all = locations
        shown = locations
        self.results = results
        self.completion = completion
        super.init()
        buildUI(title: title, placeholder: placeholder)
        selectFirstAvailable()
    }

    private func buildUI(title: String, placeholder: String) {
        let label = NSTextField(labelWithString: title)
        label.font = Theme.boldFont
        label.textColor = Theme.text

        search.placeholderString = placeholder
        search.font = Theme.font
        search.delegate = self
        search.sendsSearchStringImmediately = true

        let col = NSTableColumn(identifier: .init("loc"))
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
        guard shown.indices.contains(row), shown[row].target != nil else { return NSSound.beep() }
        let choice = shown[row]
        close()
        completion(choice)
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

    private func selectFirstAvailable() {
        let row = shown.firstIndex { $0.available && $0.target != nil } ?? 0
        if !shown.isEmpty { table.selectRowIndexes([row], byExtendingSelection: false) }
    }

    // MARK: - Search field

    func controlTextDidChange(_ obj: Notification) {
        if let results {
            shown = results(search.stringValue)
        } else {
            let query = search.stringValue.lowercased()
            shown = query.isEmpty ? all : all.filter {
                $0.title.lowercased().contains(query) || $0.detail.lowercased().contains(query)
            }
        }
        table.reloadData()
        selectFirstAvailable()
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

    private static let cellID = NSUserInterfaceItemIdentifier("loc")
    private static let digitWidth = ("0" as NSString).size(withAttributes: [.font: Theme.smallFont]).width
    private static let oneLineStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let loc = shown[row]
        let cell: FileCellView
        if let reused = tableView.makeView(withIdentifier: Self.cellID, owner: nil) as? FileCellView {
            cell = reused
        } else {
            cell = FileCellView()
            cell.identifier = Self.cellID
            let tf = NSTextField(labelWithString: "")
            tf.lineBreakMode = .byTruncatingTail
            tf.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(tf)
            cell.textField = tf
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        let text = NSMutableAttributedString(
            string: (loc.available ? "● " : "○ ") + loc.title + "   ",
            attributes: [.font: Theme.font])
        // A detail too long for the row loses its middle: a path keeps both ends.
        let room = (tableColumn?.width ?? tableView.bounds.width) - 12 - ceil(text.size().width)
        let fits = Int(room / Self.digitWidth)
        var detail = loc.detail
        if detail.count > fits, fits > 2 {
            detail = detail.prefix((fits - 1) / 2) + "…" + detail.suffix(fits - 1 - (fits - 1) / 2)
        }
        text.append(NSAttributedString(string: detail, attributes: [.font: Theme.smallFont]))
        // Whatever still doesn't fit is cut at the end: an attributed label wraps unless its own
        // paragraph style says to truncate.
        text.addAttribute(.paragraphStyle, value: Self.oneLineStyle, range: NSRange(location: 0, length: text.length))
        cell.textField?.attributedStringValue = text
        cell.setStyle(dimmed: !loc.available, marked: false, force: true)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { AlwaysActiveCursorRowView() }
}

/// The search field keeps focus, so draw the selection as if the list were focused.
final class AlwaysActiveCursorRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { true }
        set {}
    }

    override func drawSelection(in dirtyRect: NSRect) {
        Theme.cursor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 0), xRadius: 4, yRadius: 4).fill()
    }
}
