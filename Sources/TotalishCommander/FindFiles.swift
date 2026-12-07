import AppKit
import TotalishCore

// MARK: - Find files (⌥F7) and feeding the results to a panel (⌘⇧F)

extension MainWindowController {
    /// ⌥F7: opens the find window for the active panel's folder; in a panel that shows search results,
    /// for the folder that was searched. The inside of an archive is not searched.
    @objc func findFiles(_ sender: Any?) {
        guard !active.directory.isArchive else { return NSSound.beep() }
        finder.onGoTo = { [weak self] in self?.goTo(found: $0) }
        finder.show(for: active.directory.diskFolder, includeHidden: active.showHidden)
    }

    /// Return on a result: the active panel goes to the file's folder, with the cursor on the file.
    private func goTo(found file: URL) {
        guard let folder = file.parentDirectory else { return }
        finder.close()
        // The file is to be seen: a quick filter may hide it where the tab stays in its folder, and a name
        // with a dot in front needs the hidden files shown.
        if !TabRules.opensNewTab(locked: active.isLocked, from: active.directory, to: folder) { active.clearFilter() }
        if file.lastPathComponent.hasPrefix("."), !active.showHidden { toggleHidden(nil) }
        active.navigate(to: folder, focus: file.lastPathComponent)
        window?.makeFirstResponder(active.table) // a locked tab has opened a new one, which is the active one now
    }

    /// ⌘⇧F, "feed to panel": the active panel lists what was found so far in place of a folder, so the
    /// files can be marked, viewed, edited, copied, moved and deleted. A locked tab gets a new tab for it.
    @objc func feedResultsToPanel(_ sender: Any?) {
        guard let root = finder.searched, !finder.results.isEmpty else { return NSSound.beep() }
        let files = finder.results
        finder.close()
        feed(files, in: root)
    }

    /// Lists `files`, found below `root`, in the active tab; for a locked one in a new tab, which is there
    /// once its folder is listed (a remote one or an archive takes a moment; one that can't be listed gets
    /// a message and no tab).
    func feed(_ files: [URL], in root: URL) {
        let show = { [weak self] (tab: PanelController) in
            tab.showResults(files, in: root)
            self?.window?.makeFirstResponder(self?.active.table)
        }
        if active.isLocked { activeSide.newTab(then: show) } else { show(active) }
    }

    var isSearching: Bool { finder.isSearching }
    var hasSearchResults: Bool { !finder.results.isEmpty }

    /// The commands that work while the find window has the keyboard. The others act on a panel, which
    /// is then behind that window: their menu items, and with them their keys, are switched off meanwhile.
    func isFindCommand(_ action: Selector?) -> Bool {
        [#selector(findFiles(_:)), #selector(feedResultsToPanel(_:)), #selector(cancelTransfer(_:))].contains(action)
    }

    /// ⌘. goes to a running search first; false when there is none.
    func cancelSearch() -> Bool { finder.stop() }

    /// Search results are a list of files from many folders, not a folder. Says so and returns true when
    /// `panel` shows them, for the commands that need a folder there: to copy to, or to create something in.
    func refusesResults(in panel: PanelController) -> Bool {
        guard panel.directory.isSearch else { return false }
        showError("The \(panel === active ? "active" : "other") panel shows search results, not a folder.\n"
                  + "Backspace there leads back to \(panel.directory.searchRoot.displayPath).")
        return true
    }
}

/// The find window: where to search, a name pattern, text to look for inside the files, and the list of
/// what was found, which fills while the search runs. It is not modal, so the panels stay usable, and it
/// keeps its last results until the next search.
@MainActor
final class FindFiles: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    /// The list holds no more than this; a search that reaches it is stopped.
    private static let limit = 100_000

    private let window = FindPanel(contentRect: NSRect(x: 0, y: 0, width: 680, height: 480),
                                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
    private let place = NSTextField(labelWithString: "")
    private let name = NSTextField()
    private let text = NSTextField()
    private let button = NSButton(title: "Search", target: nil, action: nil)
    private let feed = NSButton(title: "Feed to Panel  ⌘⇧F", target: nil,
                                action: #selector(MainWindowController.feedResultsToPanel(_:))) // responder chain
    private let table = FindTableView()
    private let status = NSTextField(labelWithString: "")

    /// Where the next search looks, and whether it looks at hidden files: as the active panel was at ⌥F7.
    private var root: URL?
    private var includeHidden = false
    /// What the last search found, and where it looked.
    private(set) var results: [URL] = []
    private(set) var searched: URL?
    /// The search under way, for cancelling it.
    private var running: TransferProgress?
    /// How the last search ended, if not simply by finishing.
    private var note = ""
    /// Return or a double click on a result.
    var onGoTo: ((URL) -> Void)?

    override init() {
        super.init()
        window.title = "Find Files"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 480, height: 320)
        window.delegate = self

        name.placeholderString = "*.txt;report*, or part of a name (empty: every name)"
        text.placeholderString = "text inside the files (empty: search by name only)"
        for field in [name, text] {
            field.font = Theme.font
            field.target = self
            field.action = #selector(search(_:)) // Return
        }
        place.font = Theme.font
        place.lineBreakMode = .byTruncatingHead
        place.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) // a long path doesn't widen the window
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "Search in:"), place],
            [NSTextField(labelWithString: "Name:"), name],
            [NSTextField(labelWithString: "Containing:"), text],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline

        button.target = self
        button.action = #selector(searchOrStop(_:))
        status.font = Theme.smallFont
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let controls = NSStackView(views: [button, status])

        let column = NSTableColumn(identifier: .init("path"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.rowHeight = 20
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(goToSelected)
        table.onReturn = { [weak self] in self?.goToSelected() }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let hint = NSTextField(labelWithString: "Return goes to the file. ⌘. stops the search, Esc closes.")
        hint.font = Theme.smallFont
        hint.textColor = .secondaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hint.setContentHuggingPriority(.init(1), for: .horizontal) // the button sits at the right edge
        feed.setContentHuggingPriority(.required, for: .horizontal)
        let bottom = NSStackView(views: [hint, feed])

        let stack = NSStackView(views: [grid, controls, scroll, bottom])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            grid.widthAnchor.constraint(equalTo: stack.widthAnchor),
            controls.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            bottom.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        window.contentView = content
        window.setFrameAutosaveName("FindFiles")
        if !window.setFrameUsingName("FindFiles") { window.center() }
        update()
        // Quitting ends a search, so no find is left behind.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.stop() }
        }
    }

    var isSearching: Bool { running != nil }
    var hasKeyboard: Bool { keyboardInTests ?? window.isKeyWindow }
    /// Test seam: tests show no window, so they say themselves whether this one has the keyboard.
    var keyboardInTests: Bool?

    /// Brings the window up for a search below `root`. A search that is still running goes on.
    func show(for root: URL, includeHidden: Bool) {
        self.root = root
        self.includeHidden = includeHidden
        place.stringValue = root.displayPath + (includeHidden ? "" : "   (without hidden files: ⌘⇧. shows them)")
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(name)
    }

    /// Closing the window stops the search; the results stay for the next time.
    func close() { window.close() }

    func windowWillClose(_ notification: Notification) { stop() }

    @objc private func searchOrStop(_ sender: Any?) {
        if !stop() { search(sender) }
    }

    /// Starts a search with what the fields say, in place of the one under way. The keyboard goes to the
    /// list, which fills as files are found.
    @objc private func search(_ sender: Any?) {
        guard let root else { return }
        stop()
        let search = FileSearch(root: root, name: name.stringValue, text: text.stringValue, includeHidden: includeHidden)
        let progress = TransferProgress()
        running = progress
        searched = root
        results = []
        note = ""
        table.reloadData()
        window.makeFirstResponder(table)
        update()

        let (batches, found) = AsyncStream.makeStream(of: [URL].self)
        let work = Task.detached {
            defer { found.finish() }
            return Result { try search.run(progress: progress) { found.yield($0) } }
        }
        Task {
            // Another search may have started meanwhile: then this one's files are no longer wanted.
            for await batch in batches where running === progress {
                results += batch.prefix(Self.limit - results.count)
                table.noteNumberOfRowsChanged()
                if table.selectedRow < 0 { table.selectRowIndexes([0], byExtendingSelection: false) }
                if results.count >= Self.limit { progress.cancel() }
                update()
            }
            let outcome = await work.value
            guard running === progress else { return }
            running = nil
            switch outcome {
            case .success(let said):
                let complaint = said.split(whereSeparator: \.isNewline).first.map { "Not everything could be read: \($0)" }
                note = results.count >= Self.limit ? "The search stopped there: the list holds no more." : complaint ?? ""
            case .failure(let error):
                note = error.localizedDescription.split(whereSeparator: \.isNewline).joined(separator: " ")
            }
            update()
        }
    }

    /// Stops the search under way; what it found stays in the list. False when none is running.
    @discardableResult
    func stop() -> Bool {
        guard let progress = running else { return false }
        progress.cancel()
        running = nil
        note = "Stopped."
        update()
        return true
    }

    private func update() {
        button.title = isSearching ? "Stop" : "Search"
        feed.isEnabled = !results.isEmpty
        guard let searched else { return status.stringValue = "" }
        status.stringValue = isSearching
            ? "Searching \(searched.displayPath) … \(results.count) found"
            : "\(results.count) found in \(searched.displayPath). \(note)"
        status.toolTip = status.stringValue
    }

    @objc private func goToSelected() {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard results.indices.contains(row) else { return NSSound.beep() }
        onGoTo?(results[row])
    }

    // MARK: - Results list

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier else { return nil }
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? makeCell(id)
        // The path below the folder that was searched.
        // Cut by bytes: a "/" and a combining mark that starts the name after it are one Character.
        let path = results[row].remotePath.utf8, base = (searched?.remotePath ?? "").utf8
        cell.textField?.stringValue = String(decoding: path.dropFirst(base.last == UInt8(ascii: "/") ? base.count : base.count + 1),
                                             as: UTF8.self)
        cell.toolTip = cell.textField?.stringValue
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

/// Esc closes the find window, from its fields and from the list.
private final class FindPanel: NSPanel {
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}

/// The list of results: Return goes to the file under the cursor.
private final class FindTableView: NSTableView {
    var onReturn: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { onReturn?() } else { super.keyDown(with: event) } // Return, Enter
    }
}
