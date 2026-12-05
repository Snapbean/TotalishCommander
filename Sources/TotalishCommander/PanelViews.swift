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

/// Draws the TC-style cursor bar: solid navy in the active panel, an outline in the inactive one.
final class CursorRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 1, dy: 0.5)
        if isEmphasized {
            Theme.cursor.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
        } else {
            Theme.cursor.withAlphaComponent(0.7).setStroke()
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), xRadius: 3, yRadius: 3)
            path.lineWidth = 1.5
            path.setLineDash([3, 2], count: 2, phase: 0)
            path.stroke()
        }
    }
}

final class FileCellView: NSTableCellView {
    var isMarked = false { didSet { applyColors() } }
    var isDimmed = false { didSet { applyColors() } }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyColors() }
    }

    private func applyColors() {
        let onCursor = backgroundStyle == .emphasized
        let color: NSColor
        switch (onCursor, isMarked) {
        case (true, true): color = Theme.cursorMarkedText
        case (true, false): color = Theme.cursorText
        case (false, true): color = Theme.marked
        case (false, false): color = isDimmed ? Theme.dimText : Theme.text
        }
        textField?.textColor = color
    }
}

/// Path header above each panel; navy gradient when the panel is active.
final class PanelHeaderView: NSView {
    let label = NSTextField(labelWithString: "")
    var isActive = false {
        didSet {
            label.textColor = isActive ? .white : Theme.text
            needsDisplay = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = Theme.boldFont
        label.lineBreakMode = .byTruncatingHead
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3)
        if isActive {
            NSGradient(starting: Theme.headerActiveTop, ending: Theme.headerActiveBottom)?.draw(in: path, angle: -90)
        } else {
            Theme.headerInactive.setFill()
            path.fill()
        }
    }
}
