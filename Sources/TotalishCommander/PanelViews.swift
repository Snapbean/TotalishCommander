import AppKit

@MainActor
protocol FileTableViewDelegate: AnyObject {
    func tableDidBecomeActive(_ table: FileTableView)
    func tableOpenCurrent(_ table: FileTableView)
    func tableGoUp(_ table: FileTableView)
    func tableToggleMark(_ table: FileTableView)
    func tableSwitchPanel(_ table: FileTableView)
    func tableMarkAll(_ table: FileTableView)
    func tableDelete(_ table: FileTableView)
    func tableCopy(_ table: FileTableView)
    func tableCanCopy(_ table: FileTableView) -> Bool
    func tablePaste(_ table: FileTableView)
    func tableCanPaste(_ table: FileTableView) -> Bool
}

/// Table with Total Commander keyboard semantics. Keys not handled here fall through to NSTableView
/// (arrows, type-to-select) and, for F-keys, to the menu.
final class FileTableView: NSTableView {
    weak var commandDelegate: FileTableViewDelegate?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { commandDelegate?.tableDidBecomeActive(self) }
        return ok
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.function, .numericPad])
        switch (event.keyCode, mods) {
        case (48, []): commandDelegate?.tableSwitchPanel(self)          // Tab
        case (36, []), (76, []), (125, .command):                       // Return, Enter, ⌘↓
            commandDelegate?.tableOpenCurrent(self)
        case (51, []), (126, .command): commandDelegate?.tableGoUp(self) // Backspace, ⌘↑
        case (51, .command): commandDelegate?.tableDelete(self)          // ⌘⌫ like Finder
        case (49, []), (114, []): commandDelegate?.tableToggleMark(self) // Space, Insert
        case (53, []): NSApp.sendAction(#selector(NSResponder.cancelOperation(_:)), to: nil, from: self) // Esc
        case (69, []): NSApp.sendAction(#selector(MainWindowController.markByPattern(_:)), to: nil, from: self)   // Num+
        case (78, []): NSApp.sendAction(#selector(MainWindowController.unmarkByPattern(_:)), to: nil, from: self) // Num−
        case (67, []): NSApp.sendAction(#selector(MainWindowController.invertMarks(_:)), to: nil, from: self)     // Num*
        case (115, []): moveCursor(to: 0)                                // Home
        case (119, []): moveCursor(to: numberOfRows - 1)                 // End
        case (116, []): moveCursor(by: -visibleRowCount)                 // Page Up
        case (121, []): moveCursor(by: visibleRowCount)                  // Page Down
        default: super.keyDown(with: event)
        }
    }

    override func selectAll(_ sender: Any?) {
        commandDelegate?.tableMarkAll(self)
    }

    /// ⌘C puts the files on the pasteboard, for Finder to paste.
    @objc func copy(_ sender: Any?) {
        commandDelegate?.tableCopy(self)
    }

    /// ⌘V copies the files on the pasteboard, from Finder or a panel, into the folder the panel shows.
    @objc func paste(_ sender: Any?) {
        commandDelegate?.tablePaste(self)
    }

    /// NSTableView disables Select All for a single-selection table; here it marks all files.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) { return commandDelegate?.tableCanCopy(self) ?? false }
        if item.action == #selector(paste(_:)) { return commandDelegate?.tableCanPaste(self) ?? false }
        return item.action == #selector(selectAll(_:)) || super.validateUserInterfaceItem(item)
    }

    var visibleRowCount: Int {
        max(1, Int(visibleRect.height / (rowHeight + intercellSpacing.height)) - 1)
    }

    func moveCursor(by delta: Int) {
        moveCursor(to: max(selectedRow, 0) + delta)
    }

    func moveCursor(to row: Int) {
        guard numberOfRows > 0 else { return }
        let r = min(max(row, 0), numberOfRows - 1)
        selectRowIndexes([r], byExtendingSelection: false)
        scrollRowToVisible(r)
    }
}

/// Draws the TC-style cursor bar: solid navy in the active panel, a pale tint in the inactive one.
final class CursorRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        (isEmphasized ? Theme.cursor : Theme.cursorInactive).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 0), xRadius: 4, yRadius: 4).fill()
    }
}

/// Column header drawn in the panel's own style: small monospaced capitals, with an arrow on the sorted column.
final class ColumnHeaderCell: NSTableHeaderCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        Theme.panelBackground.setFill()
        cellFrame.fill()
        Theme.border.setFill()
        NSRect(x: cellFrame.minX, y: cellFrame.maxY - 1, width: cellFrame.width, height: 1).fill()

        var title = stringValue.uppercased()
        var color = Theme.dimText
        if let table = (controlView as? NSTableHeaderView)?.tableView,
           let column = table.tableColumns.first(where: { $0.headerCell === self }),
           let sort = table.sortDescriptors.first, sort.key == column.identifier.rawValue {
            title += sort.ascending ? " ▲" : " ▼"
            color = Theme.text
        }
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byClipping
        let text = NSAttributedString(string: title, attributes: [
            .font: Theme.columnHeaderFont, .foregroundColor: color, .kern: 0.8, .paragraphStyle: style,
        ])
        let height = text.size().height
        text.draw(in: NSRect(x: cellFrame.minX + 8, y: cellFrame.midY - height / 2,
                             width: cellFrame.width - 16, height: height))
    }

    override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView) {
        draw(withFrame: cellFrame, in: controlView)
    }
}

final class FileCellView: NSTableCellView {
    private var _isMarked = false
    private var _isDimmed = false
    /// False until the theme colors were first applied: a new label starts in the system label color.
    private var colorsApplied = false
    var isMarked: Bool {
        get { _isMarked }
        set {
            guard newValue != _isMarked else { return }
            _isMarked = newValue
            applyColors()
        }
    }
    var isDimmed: Bool {
        get { _isDimmed }
        set {
            guard newValue != _isDimmed else { return }
            _isDimmed = newValue
            applyColors()
        }
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { if backgroundStyle != oldValue { applyColors() } }
    }

    func setStyle(dimmed: Bool, marked: Bool, force: Bool = false) {
        let changed = _isDimmed != dimmed || _isMarked != marked
        _isDimmed = dimmed
        _isMarked = marked
        if force || changed || !colorsApplied { applyColors() }
    }

    private func applyColors() {
        let onCursor = backgroundStyle == .emphasized
        let color: NSColor
        switch (onCursor, _isMarked) {
        case (true, true): color = Theme.cursorMarkedText
        case (true, false): color = Theme.cursorText
        case (false, true): color = Theme.marked
        case (false, false): color = _isDimmed ? Theme.dimText : Theme.text
        }
        textField?.textColor = color
        colorsApplied = textField != nil
    }
}

/// Rounded, bordered card holding a panel's header and file list.
final class PanelCardView: NSView {
    override var wantsUpdateLayer: Bool { true }

    // Called again whenever the system switches between light and dark.
    override func updateLayer() {
        layer?.backgroundColor = Theme.panelBackground.cgColor
        layer?.borderColor = Theme.border.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = Theme.cornerRadius
        layer?.masksToBounds = true
    }
}

/// Path header at the top of each panel; navy when the panel is active.
final class PanelHeaderView: NSView {
    let label = NSTextField(labelWithString: "")
    var isActive = false {
        didSet {
            label.textColor = isActive ? .white : Theme.dimText
            needsDisplay = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = Theme.boldFont
        label.lineBreakMode = .byTruncatingHead
        // A long path is cut at its head; it must not widen the window past the screen.
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        (isActive ? Theme.cursor : Theme.headerInactive).setFill()
        bounds.fill()
    }
}
