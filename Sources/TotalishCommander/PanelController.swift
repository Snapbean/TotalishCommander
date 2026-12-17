import AppKit
import TotalishCore
import UniformTypeIdentifiers

@MainActor
protocol PanelControllerDelegate: AnyObject {
    func panelDidBecomeActive(_ panel: PanelController)
    func panelRequestsSwitch(_ panel: PanelController)
    func panelRequestsDelete(_ panel: PanelController)
    func panelDidChangeDirectory(_ panel: PanelController)
    func panelDidChangeSort(_ panel: PanelController)
    func panelCursorDidMove(_ panel: PanelController)
    func panelRequestsOpenRemoteFile(_ panel: PanelController, _ item: FileItem)
    func panelRequestsNewTab(_ panel: PanelController, at url: URL, focus: String?)
    func panel(_ panel: PanelController, dropped sources: [URL], from source: PanelController?, into destination: URL, move: Bool)
    func beginActivity(_ description: String) -> UUID
    func endActivity(_ id: UUID)
    func showError(_ message: String)
    /// macOS privacy protection refused to list `folder`.
    func showAccessDenied(_ folder: URL, error: Error)
}

/// One tab of a side of the commander: path header, file table and status line.
final class PanelController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, FileTableViewDelegate {
    weak var delegate: PanelControllerDelegate?

    private(set) var directory: URL
    /// A locked tab stays in its folder: going elsewhere opens a new tab.
    var isLocked = false
    /// A listing has arrived at least once. A tab restored at launch has none until it is shown.
    private(set) var isListed = false
    /// Called once with whether the next listing arrived (true) or failed (false): a new tab is only
    /// added to its panel when it has something to show.
    var onFirstListing: ((Bool) -> Void)?
    /// The rows shown: the listing narrowed by the quick filter.
    private(set) var items: [FileItem] = []
    /// The whole listing of `directory`, including what the quick filter hides.
    private(set) var allItems: [FileItem] = []
    private(set) var filter = "" {
        didSet { compiledFilter = NamePattern(filter, containing: true) }
    }
    private var compiledFilter = NamePattern("", containing: true)
    private(set) var marked: Set<URL> = []
    /// The files of the drag that started in this panel, while it lasts.
    var dragged: [URL] = []
    var showHidden = false
    private(set) var sortOrder: FileSortOrder
    /// Folder sizes calculated with Space or ⌥⇧Return, by URL. Forgotten whenever the folder is listed again.
    private(set) var folderSizes: [URL: Int64] = [:]
    /// Folders waiting for their size, in order; the first one is being measured. One at a time:
    /// each is a blocking walk or an ssh session.
    private var sizeQueue: [URL] = []
    /// The same folders, for looking one up.
    private var sizesPending: Set<URL> = []
    /// The waiting folders whose failure is worth an alert: asked for with ⌥⇧Return, not with Space.
    private var sizeAlerts: Set<URL> = []
    /// The run working through `sizeQueue`, for cancelling it.
    private var sizeRun: TransferProgress?
    /// Sizes have arrived that the table will show in a moment.
    private var sizeRefreshScheduled = false

    let table = FileTableView()
    private let header = PanelHeaderView()
    private let status = NSTextField(labelWithString: "")
    let filterField = FilterField()
    /// Makes room for `filterField` below the file list while it is shown.
    private var filterInset: NSLayoutConstraint!

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "dd.MM.yyyy HH:mm"
        return f
    }()
    private static let sizeFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f
    }()

    init(directory: URL, sortOrder: FileSortOrder) {
        self.directory = directory
        self.sortOrder = sortOrder
        super.init(nibName: nil, bundle: nil)
        // Quitting ends a size calculation, so no `du` is left behind on its ssh connection.
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                                              queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.cancelSizing() }
        }
    }

    /// Tabs come and go, so each takes its observer with it. Written once, in `init`.
    nonisolated(unsafe) private var quitObserver: NSObjectProtocol?

    deinit {
        if let quitObserver { NotificationCenter.default.removeObserver(quitObserver) }
    }

    required init?(coder: NSCoder) { fatalError() }

    var isActive = false {
        didSet { header.isActive = isActive }
    }

    var cursorItem: FileItem? {
        let row = table.selectedRow
        return items.indices.contains(row) ? items[row] : nil
    }

    /// Marked items, or the item under the cursor when nothing is marked. Never includes "..".
    /// Marks on entries hidden by the quick filter don't count.
    var selectedSources: [URL] {
        let sources = items.filter { marked.contains($0.url) }.map(\.url)
        if !sources.isEmpty { return sources }
        guard let item = cursorItem, !item.isParentLink else { return [] }
        return [item.url]
    }

    /// Cheap check for menu validation without allocating `selectedSources`.
    var hasSelectedSources: Bool {
        if !marked.isEmpty, items.contains(where: { marked.contains($0.url) }) { return true }
        return cursorItem.map { !$0.isParentLink } ?? false
    }

    // MARK: - View

    override func loadView() {
        let root = NSView()

        for (id, title, width, align) in [
            ("name", "Name", 260.0, NSTextAlignment.left),
            ("ext", "Ext", 52.0, .left),
            ("size", "Size", 80.0, .right),
            ("date", "Date", 130.0, .left),
        ] {
            let col = NSTableColumn(identifier: .init(id))
            col.title = title
            col.width = width
            col.minWidth = 40
            let headerCell = ColumnHeaderCell(textCell: title)
            headerCell.alignment = align
            col.headerCell = headerCell
            col.resizingMask = id == "name" ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            // Size and date are most useful largest/newest first.
            col.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: id == "name" || id == "ext")
            table.addTableColumn(col)
        }
        table.sortDescriptors = [NSSortDescriptor(key: sortOrder.key.rawValue, ascending: sortOrder.ascending)]
        table.style = .plain
        table.rowHeight = 22
        table.intercellSpacing = NSSize(width: 12, height: 0)
        table.headerView?.frame.size.height = 26
        table.backgroundColor = Theme.panelBackground
        table.gridStyleMask = []
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = false
        table.allowsTypeSelect = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.commandDelegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        enableDragAndDrop()

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.panelBackground

        // Header and file list share one rounded card.
        let frame = PanelCardView()
        frame.wantsLayer = true
        for v in [header, scroll, filterField] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            frame.addSubview(v)
        }
        filterField.delegate = self
        filterField.isHidden = true
        filterInset = scroll.bottomAnchor.constraint(equalTo: frame.bottomAnchor)

        header.label.stringValue = directory.displayPath // until the first listing arrives
        status.font = Theme.smallFont
        status.textColor = Theme.dimText
        status.lineBreakMode = .byTruncatingTail

        for v in [frame, status] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: frame.topAnchor),
            header.leadingAnchor.constraint(equalTo: frame.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: frame.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: frame.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: frame.trailingAnchor),
            filterInset,
            filterField.leadingAnchor.constraint(equalTo: frame.leadingAnchor, constant: 6),
            filterField.trailingAnchor.constraint(equalTo: frame.trailingAnchor, constant: -6),
            filterField.bottomAnchor.constraint(equalTo: frame.bottomAnchor, constant: -5),
            frame.topAnchor.constraint(equalTo: root.topAnchor),
            frame.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            frame.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            status.topAnchor.constraint(equalTo: frame.bottomAnchor, constant: 6),
            status.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            status.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            status.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }

    // MARK: - Navigation

    /// Bumped on every navigation so a slow remote listing can't overwrite a newer one.
    private var loadGeneration = 0
    /// A remote listing is on its way; refreshes must not supersede it.
    private var isLoadingRemote = false

    /// Loads `url`; the cursor lands on `focus` (by name) when given, otherwise on the first entry.
    /// Local folders load synchronously (returns false on failure); remote ones load in the background.
    @discardableResult
    func navigate(to url: URL, focus: String? = nil, keepSizes: Bool = false) -> Bool {
        navigate(to: url, focus: focus, keepSizes: keepSizes, step: nil)
    }

    /// `step` is the history entry this leads to, when it is a step back or forward; `results` are the
    /// files to list at `url` when that stands for search results newly fed or from the history.
    @discardableResult
    private func navigate(to url: URL, focus: String?, keepSizes: Bool = false, step: Int?,
                          results: [URL]? = nil) -> Bool {
        // The results that are shown are listed again from their history entry. Otherwise search results
        // exist only in the tab they were fed to: anywhere else, the folder that was searched is shown.
        let results = results ?? (url == directory ? shownResults : nil)
        if url.isSearch, results == nil { return navigate(to: url.searchRoot, focus: focus, keepSizes: keepSizes) }
        if TabRules.opensNewTab(locked: isLocked, from: directory, to: url) {
            delegate?.panelRequestsNewTab(self, at: url, focus: focus)
            return true
        }
        loadGeneration += 1
        historyStep = step
        isLoadingRemote = false // any earlier load is superseded; loadRemote sets it again
        // An archive is read in the background too: a big one takes a while. So are search results.
        if url.isRemote || url.isArchive || url.isSearch {
            loadRemote(url, focus: focus, keepSizes: keepSizes, generation: loadGeneration, results: results)
            return true
        }
        let target = url.standardizedFileURL
        do {
            apply(try DirectoryLister.list(target, showHidden: showHidden, sort: sortOrder), at: target, focus: focus,
                  keepSizes: keepSizes)
            return true
        } catch {
            if PrivacyAccess.isBlockedByPrivacy(error) {
                delegate?.showAccessDenied(target, error: error)
            } else {
                delegate?.showError("Cannot open \(target.path):\n\(error.localizedDescription)")
            }
            historyStep = nil
            firstListing(arrived: false)
            return false
        }
    }

    private func firstListing(arrived: Bool) {
        let report = onFirstListing
        onFirstListing = nil
        report?(arrived)
    }

    /// The files of the search results this tab shows, kept with their entry in `history` like those of
    /// the results it has left; nil while it shows a folder. Never those of a listing still on its way.
    private var shownResults: [URL]? {
        directory.isSearch && history.entries.indices.contains(history.index) ? history.entries[history.index].files : nil
    }

    /// "Feed to panel": lists `files`, found below `root`, in place of a folder. The entries are the files
    /// themselves, so the file commands work on them; a refresh drops the ones that are gone.
    func showResults(_ files: [URL], in root: URL) {
        navigate(to: .searchResults(in: root), focus: nil, step: nil, results: files)
    }

    private func loadRemote(_ target: URL, focus: String?, keepSizes: Bool, generation: Int, results: [URL]?) {
        status.stringValue = "Loading \(target.displayPath) …"
        isLoadingRemote = true
        let (hidden, sort, files) = (showHidden, sortOrder, results ?? [])
        Task {
            let result = await Task.detached {
                Result {
                    try target.isSearch ? FileSearch.list(files, in: target.searchRoot, sort: sort)
                        : target.isArchive ? Archive.list(target, showHidden: hidden, sort: sort)
                                           : SFTP.list(target, showHidden: hidden, sort: sort)
                }
            }.value
            guard generation == loadGeneration else { return } // superseded by a newer navigation
            isLoadingRemote = false
            switch result {
            case .success(let list):
                apply(list, at: target, focus: focus, keepSizes: keepSizes, results: results)
            case .failure(let error):
                historyStep = nil
                updateStatus()
                if target == directory, target.isArchive {
                    // The archive shown here is gone or can no longer be read: leave it, or every refresh
                    // (the window becoming active again, as it does when the message closes) would fail anew.
                    let fm = FileManager.default
                    var folder = target.diskFolder
                    while !fm.fileExists(atPath: folder.path), folder.path != "/" { folder = folder.deletingLastPathComponent() }
                    isLocked = false // nothing left to stay in
                    navigate(to: folder, focus: target.archiveFile.lastPathComponent)
                    guard fm.fileExists(atPath: target.archiveFile.path) else { return }
                }
                delegate?.showError("Cannot open \(target.displayPath):\n\(error.localizedDescription)")
                firstListing(arrived: false)
            }
        }
    }

    /// `results` are the files that were listed when `target` stands for search results.
    private func apply(_ list: [FileItem], at target: URL, focus: String?, keepSizes: Bool = false,
                       results: [URL]? = nil) {
        loadViewIfNeeded()
        let changed = target != directory
        // The cursor is still where it was in the folder that is left here. A step may lead to an entry
        // for the folder that is shown (a → b → a); listing what is shown again is no visit.
        if let step = historyStep, history.entries.indices.contains(step), history.entries[step].location == target {
            history.move(to: step, leaving: cursorItem?.title)
        } else {
            history.visit(target, files: results, leaving: cursorItem?.title)
        }
        historyStep = nil
        directory = target
        if changed, !filterField.isHidden { // the filter belongs to the folder it was typed in
            filter = ""
            closeFilterField()
        }
        // The listing is new, so the sizes might not be true any more: they go, and what was still being
        // calculated starts over. Only the automatic refresh keeps the sizes of folders that look untouched.
        let waiting = changed ? [] : sizeQueue.filter { url in list.contains { $0.url == url && $0.isDirectory } }
        let alerts = sizeAlerts
        cancelSizing()
        if keepSizes, !changed {
            let dates = Dictionary(allItems.map { ($0.url, $0.modified) }, uniquingKeysWith: { first, _ in first })
            let untouched = Set(list.filter { dates[$0.url] == $0.modified }.map(\.url))
            folderSizes = folderSizes.filter { untouched.contains($0.key) }
        } else {
            folderSizes = [:]
        }
        allItems = sortOrder.key == .size && !folderSizes.isEmpty ? sortOrder.sorted(list, folderSizes: folderSizes) : list
        items = visible(allItems)
        if changed { marked = [] } else { marked = marked.intersection(list.map(\.url)) }
        header.label.stringValue = directory.displayPath
        table.reloadData()
        let row = focus.flatMap { name in items.firstIndex { $0.title == name } } ?? 0
        table.moveCursor(to: row)
        updateStatus()
        if changed { delegate?.panelDidChangeDirectory(self) }
        calculateSizes(of: waiting, alert: false)
        sizeAlerts = alerts.intersection(waiting)
        isListed = true
        firstListing(arrived: true)
    }

    /// Re-reads the current directory, keeping the cursor on the same file if it still exists.
    /// `keepSizes` is for the automatic refresh: folder sizes stay where the folder's date hasn't changed.
    func reload(focus: String? = nil, keepSizes: Bool = false) {
        // A navigation still loading would be discarded by this refresh (e.g. the window regaining focus).
        guard !isLoadingRemote else { return }
        // The automatic refresh leaves search results on a remote machine alone, like its folders.
        if keepSizes, directory.isSearch, directory.searchRoot.isRemote { return }
        let name = focus ?? cursorItem?.title
        if directory.isRemote || directory.isArchive || directory.isSearch {
            navigate(to: directory, focus: name, keepSizes: keepSizes)
            return
        }
        if !navigate(to: directory, focus: name, keepSizes: keepSizes) {
            // Directory vanished: walk up until something can be listed.
            var url = directory.deletingLastPathComponent()
            while !FileManager.default.fileExists(atPath: url.path), url.path != "/" {
                url = url.deletingLastPathComponent()
            }
            isLocked = false // nothing left to stay in
            navigate(to: url)
        }
    }

    /// Re-reads a local directory off the main thread (used by automatic focus refreshes so large
    /// folders never stall the UI when switching back to the app).
    func reloadInBackground(focus: String? = nil, keepSizes: Bool = false) {
        guard !isLoadingRemote else { return }
        if directory.isRemote || directory.isArchive || directory.isSearch {
            reload(focus: focus, keepSizes: keepSizes)
            return
        }
        let target = directory.standardizedFileURL
        let (hidden, sort) = (showHidden, sortOrder)
        loadGeneration += 1
        let generation = loadGeneration
        Task {
            let result = await Task.detached {
                Result { try DirectoryLister.list(target, showHidden: hidden, sort: sort) }
            }.value
            guard generation == loadGeneration else { return }
            let liveFocus = focus ?? cursorItem?.title
            switch result {
            case .success(let list):
                // Sorted under the order of when it started: the user may have chosen another since.
                let sorted = sort == sortOrder ? list : sortOrder.sorted(list, folderSizes: [:])
                apply(sorted, at: target, focus: liveFocus, keepSizes: keepSizes)
            case .failure:
                // Directory vanished or became unreadable: fall back to the synchronous walk-up path.
                reload(focus: liveFocus, keepSizes: keepSizes)
            }
        }
    }

    /// Sorts by `key`; choosing the current key again reverses the direction.
    func sort(by key: SortKey) {
        let ascending = key == sortOrder.key ? !sortOrder.ascending : (key == .name || key == .ext)
        // Setting sortDescriptors triggers sortDescriptorsDidChange, which applies the order.
        table.sortDescriptors = [NSSortDescriptor(key: key.rawValue, ascending: ascending)]
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let d = tableView.sortDescriptors.first, let key = d.key.flatMap(SortKey.init(rawValue:)) else { return }
        let order = FileSortOrder(key: key, ascending: d.ascending)
        guard order != sortOrder else { return }
        sortOrder = order
        // A background reload still running was sorted under the old order: it re-sorts its result.
        delegate?.panelDidChangeSort(self)
        let cursorName = cursorItem?.title
        allItems = order.sorted(allItems, folderSizes: folderSizes)
        items = visible(allItems)
        table.reloadData()
        table.moveCursor(to: cursorName.flatMap { name in items.firstIndex { $0.title == name } } ?? 0)
    }

    func clearMarks() {
        marked = []
        table.reloadData()
        updateStatus()
    }

    /// After a file operation: its sources were the visible marks, so only those go.
    /// Marks on entries the quick filter hides stay.
    func clearVisibleMarks() {
        marked.subtract(items.map(\.url))
        table.reloadData()
        updateStatus()
    }

    func markAll() {
        marked.formUnion(items.filter { !$0.isParentLink }.map(\.url))
        table.reloadData()
        updateStatus()
    }

    /// Marks or unmarks the visible entries matching `pattern`; false when there are none.
    func mark(_ pattern: NamePattern, _ on: Bool) -> Bool {
        let urls = items.filter(pattern.matches).map(\.url)
        if on { marked.formUnion(urls) } else { marked.subtract(urls) }
        table.reloadData()
        updateStatus()
        return !urls.isEmpty
    }

    /// Flips the marks of the visible entries.
    func invertMarks() {
        marked.formSymmetricDifference(items.filter { !$0.isParentLink }.map(\.url))
        table.reloadData()
        updateStatus()
    }

    /// Marks exactly `urls` among the visible entries (compare folders); false when none of them is visible.
    func setMarks(_ urls: Set<URL>) -> Bool {
        let shown = urls.intersection(items.map(\.url))
        marked.subtract(items.map(\.url))
        marked.formUnion(shown)
        table.reloadData()
        updateStatus()
        return !shown.isEmpty
    }

    // MARK: - Quick filter

    /// Narrows the rows to the names containing `text` (or matching it, when it has wildcards). ".." always stays.
    func setFilter(_ text: String) {
        filter = text
        let cursorName = cursorItem.flatMap { $0.isParentLink ? nil : $0.title }
        items = visible(allItems)
        table.reloadData()
        // Stay on the same file; from ".." or a file the filter hid, go to the first match.
        let firstMatch = isFiltering && items.count > 1 && items[0].isParentLink ? 1 : 0
        table.moveCursor(to: cursorName.flatMap { name in items.firstIndex { $0.title == name } } ?? firstMatch)
        updateStatus()
        // The same row may now hold another file, which the table doesn't report as a cursor move.
        delegate?.panelCursorDidMove(self)
    }

    /// Whether the filter text holds a pattern at all, not just spaces or ";".
    var isFiltering: Bool { !compiledFilter.isEmpty }

    private func visible(_ list: [FileItem]) -> [FileItem] {
        compiledFilter.isEmpty ? list : list.filter { $0.isParentLink || compiledFilter.matches($0) }
    }

    func showFilterField(_ show: Bool) {
        filterField.isHidden = !show
        filterInset.constant = show ? -(filterField.intrinsicContentSize.height + 10) : 0
    }

    /// Empties and hides the field; the keyboard goes back to the file list.
    func closeFilterField() {
        filterField.stringValue = ""
        if filterField.currentEditor() != nil { view.window?.makeFirstResponder(table) }
        showFilterField(false)
    }

    // MARK: - History (⌘[ / ⌘])

    /// The folders this tab went through. A tab starts its own: a new tab does not take over the one of
    /// the tab it was opened from, and nothing of it is kept for the next launch.
    private(set) var history = FolderHistory()
    /// The history entry the navigation under way leads to, when it is a step back or forward.
    private var historyStep: Int?

    /// Where Back and Forward step from: the shown entry, or the one a step still being listed leads to,
    /// so that a second ⌘[ during a slow listing goes one folder further.
    var historyPosition: Int { historyStep ?? history.index }

    /// ⌘[ (-1) and ⌘] (1); false at the end of the history.
    func stepInHistory(_ delta: Int) -> Bool {
        guard let index = history.index(stepping: delta, from: historyPosition) else { return false }
        goToHistory(index)
        return true
    }

    /// Goes to the history entry at `index`, with the cursor on the entry it was on when that folder was
    /// left. A locked tab opens it in a new tab and stays where it is, in its history too. A folder on
    /// this Mac that is gone gets the usual message and leaves the history.
    func goToHistory(_ index: Int) {
        // Where the tab is, or is on its way to: a listing under way is not started over.
        guard history.entries.indices.contains(index), index != historyPosition else { return }
        let entry = history.entries[index]
        if !navigate(to: entry.location, focus: entry.cursor, step: index, results: entry.files),
           !FileManager.default.fileExists(atPath: entry.location.path) {
            history.remove(at: index)
        }
    }

    private func goUp() {
        guard let parent = directory.parentDirectory else { return }
        navigate(to: parent, focus: directory.lastPathComponent)
    }

    private func open(_ item: FileItem) {
        if item.isParentLink {
            goUp()
        } else if item.url.isArchive {
            // Inside an archive: folders open in place, files through a temporary copy like remote ones.
            if item.isDirectory { navigate(to: item.url) } else { delegate?.panelRequestsOpenRemoteFile(self, item) }
        } else if item.url.isRemote {
            openRemote(item)
        } else if item.isDirectory && !NSWorkspace.shared.isFilePackage(atPath: item.url.resolvingSymlinksInPath().path) {
            navigate(to: item.url)
        } else if !item.isDirectory && Archive.isArchive(item.name) {
            navigate(to: .archive(item.url.standardizedFileURL))
        } else {
            NSWorkspace.shared.open(item.url)
        }
    }

    private func openRemote(_ item: FileItem) {
        if item.isDirectory {
            navigate(to: item.url)
            return
        }
        guard item.isSymlink else {
            delegate?.panelRequestsOpenRemoteFile(self, item)
            return
        }
        // Symlinks: SFTP doesn't say what they point at, so ask the server.
        Task {
            let isDir = await Task.detached { (try? SFTP.isDirectory(item.url)) ?? false }.value
            if isDir { navigate(to: item.url) } else { delegate?.panelRequestsOpenRemoteFile(self, item) }
        }
    }

    @objc private func doubleClicked() {
        // A background refresh may have shortened the list while the click was tracked.
        guard items.indices.contains(table.clickedRow) else { return }
        open(items[table.clickedRow])
    }

    // MARK: - Status

    private func updateStatus() {
        let files = items.filter { !$0.isDirectory }
        let dirs = items.filter { $0.isDirectory && !$0.isParentLink }
        let markedFiles = files.filter { marked.contains($0.url) }
        let markedDirs = dirs.filter { marked.contains($0.url) }
        let fmt = Self.sizeFormatter
        let hidden = allItems.count - items.count
        // A folder counts with its size once that has been calculated.
        let bytes = { (list: [FileItem]) in list.reduce(0) { $0 + ($1.isDirectory ? self.folderSizes[$1.url] ?? 0 : $1.size) } }
        status.stringValue = (!isFiltering ? "" :"Filter \"\(filter)\" hides \(hidden): ") + String(
            format: "%@ / %@ in %d / %d file(s), %d / %d dir(s)",
            fmt.string(fromByteCount: bytes(markedFiles + markedDirs)),
            fmt.string(fromByteCount: bytes(files + dirs)),
            markedFiles.count, files.count, markedDirs.count, dirs.count)
    }

    // MARK: - Folder sizes

    /// Queues `folders` for having their sizes calculated in the background, one after the other.
    /// With `alert`, the folders that can't be measured are named in a message once the queue is empty;
    /// without it they just stay `<DIR>`.
    func calculateSizes(of folders: [URL], alert: Bool) {
        let folders = folders.filter { !sizesPending.contains($0) }
        guard !folders.isEmpty else { return }
        sizeQueue += folders
        sizesPending.formUnion(folders)
        if alert { sizeAlerts.formUnion(folders) }
        redrawRows()
        guard sizeRun == nil else { return } // the run under way gets to them
        let progress = TransferProgress()
        sizeRun = progress
        // The activity ends through the delegate it began with: a tab closed meanwhile no longer has one.
        let delegate = delegate
        let activity = delegate?.beginActivity("Calculating folder sizes … (⌘. cancels)")
        Task {
            var errors: [String] = []
            while !progress.isCancelled, let folder = sizeQueue.first {
                let result = await Task.detached { Result { try FolderSize.measure(folder, progress: progress) } }.value
                // Cancelled with ⌘. or by a new listing: `cancelSizing` has emptied the queue, and another
                // run may be at work on a new one.
                if progress.isCancelled { break }
                sizeQueue.removeFirst()
                sizesPending.remove(folder)
                switch result {
                case .success(let size):
                    folderSizes[folder] = size
                case .failure(let error):
                    if sizeAlerts.contains(folder) { errors.append("\(folder.lastPathComponent): \(error.localizedDescription)") }
                }
                sizeAlerts.remove(folder)
                showSizesSoon()
            }
            if let activity { delegate?.endActivity(activity) }
            guard !progress.isCancelled else { return }
            sizeRun = nil
            showSizes()
            if !errors.isEmpty {
                let more = errors.count > 15 ? "\n…and \(errors.count - 15) more" : ""
                delegate?.showError("Cannot calculate the size of:\n" + errors.prefix(15).joined(separator: "\n") + more)
            }
        }
    }

    var isSizing: Bool { sizeRun != nil }

    /// Stops the calculation under way and forgets the folders waiting; false when there is none.
    @discardableResult
    func cancelSizing() -> Bool {
        guard let run = sizeRun else { return false }
        run.cancel()
        sizeRun = nil
        sizeQueue = []
        sizesPending = []
        sizeAlerts = []
        redrawRows()
        return true
    }

    /// Shows the sizes a quarter of a second from now, however many arrive until then.
    private func showSizesSoon() {
        guard !sizeRefreshScheduled else { return }
        sizeRefreshScheduled = true
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            sizeRefreshScheduled = false
            showSizes()
        }
    }

    /// Shows the sizes as they are now. Sorted by size the rows may move; the cursor stays on its file,
    /// and the list scrolls only if that file moved.
    private func showSizes() {
        let sorted = sortOrder.key == .size ? sortOrder.sorted(allItems, folderSizes: folderSizes) : allItems
        if sorted == allItems {
            redrawRows()
        } else {
            let (cursorName, cursorRow) = (cursorItem?.title, table.selectedRow)
            allItems = sorted
            items = visible(allItems)
            table.reloadData()
            let row = cursorName.flatMap { name in items.firstIndex { $0.title == name } } ?? 0
            if row == cursorRow {
                table.selectRowIndexes([row], byExtendingSelection: false)
            } else {
                table.moveCursor(to: row)
            }
        }
        updateStatus()
    }

    /// Redraws the rows that have views in place. Unlike `reloadData()` this leaves the cursor where it is.
    /// Rows the table prepared beyond the visible ones (for scrolling) are redrawn too, or they would keep
    /// their old content; rows without a view get theirs fresh when they are shown.
    private func redrawRows() {
        var rows = IndexSet()
        table.enumerateAvailableRowViews { _, row in rows.insert(row) }
        guard !rows.isEmpty else { return }
        table.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(0..<table.numberOfColumns))
    }

    // MARK: - FileTableViewDelegate

    func tableDidBecomeActive(_ table: FileTableView) { delegate?.panelDidBecomeActive(self) }
    func tableSwitchPanel(_ table: FileTableView) { delegate?.panelRequestsSwitch(self) }
    func tableGoUp(_ table: FileTableView) { goUp() }
    func tableMarkAll(_ table: FileTableView) { markAll() }
    func tableDelete(_ table: FileTableView) { delegate?.panelRequestsDelete(self) }
    func tableCopy(_ table: FileTableView) { Self.write(pasteboardSources, to: .general) }
    func tableCanCopy(_ table: FileTableView) -> Bool { !pasteboardSources.isEmpty }
    func tableCanPaste(_ table: FileTableView) -> Bool { !pastedSources(from: .general).isEmpty }

    func tablePaste(_ table: FileTableView) {
        let sources = pastedSources(from: .general)
        guard !sources.isEmpty else { return NSSound.beep() }
        delegate?.panel(self, dropped: sources, from: nil, into: directory, move: false)
    }

    func tableOpenCurrent(_ table: FileTableView) {
        if let item = cursorItem { open(item) }
    }

    func tableToggleMark(_ table: FileTableView) {
        let row = table.selectedRow
        guard let item = cursorItem else { return }
        if !item.isParentLink {
            if marked.contains(item.url) { marked.remove(item.url) } else { marked.insert(item.url) }
            // Not a link to a folder: it may lead to a whole disk.
            if item.isDirectory, !item.isSymlink, marked.contains(item.url), folderSizes[item.url] == nil {
                calculateSizes(of: [item.url], alert: false)
            }
            table.reloadData(forRowIndexes: [row], columnIndexes: IndexSet(0..<table.numberOfColumns))
            updateStatus()
        }
        table.moveCursor(to: row + 1)
    }

    // MARK: - Table data

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableViewSelectionDidChange(_ notification: Notification) { delegate?.panelCursorDidMove(self) }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { CursorRowView() }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        tableColumn?.identifier.rawValue == "name" ? items[row].name : nil
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier else { return nil }
        let item = items[row]
        let colID = id.rawValue
        let cell = makeCell(id, withIcon: colID == "name")
        let tf = cell.textField!
        tf.font = Theme.font
        tf.alignment = colID == "size" ? .right : .left

        var dimCell = item.isHidden
        switch colID {
        case "name":
            if item.isParentLink {
                tf.stringValue = ".."
                cell.imageView?.image = Self.parentIcon
            } else {
                tf.stringValue = item.shownIn + (item.isDirectory ? item.name : item.baseName) // search results: with the folder
                cell.imageView?.image = Self.icon(for: item)
                if item.isDirectory { tf.font = Theme.boldFont }
            }
        case "ext":
            tf.stringValue = item.fileExtension
        case "size":
            let folderSize = item.isDirectory && !sizesPending.contains(item.url) ? folderSizes[item.url] : nil
            if item.isDirectory, folderSize == nil {
                tf.stringValue = sizesPending.contains(item.url) ? "…" : "<DIR>"
                dimCell = true
            } else {
                tf.stringValue = Self.sizeFormatter.string(fromByteCount: folderSize ?? item.size)
            }
        case "date":
            tf.stringValue = item.modified.map(Self.dateFormatter.string(from:)) ?? ""
            dimCell = true
        default:
            break
        }
        cell.setStyle(dimmed: dimCell, marked: !marked.isEmpty && marked.contains(item.url))
        return cell
    }

    private static let parentIcon = NSImage(systemSymbolName: "arrow.turn.left.up", accessibilityDescription: "Parent")
    private static let folderIcon = NSWorkspace.shared.icon(for: .folder)
    private static let symlinkIcon = NSWorkspace.shared.icon(for: .symbolicLink)
    private static var extensionIcons: [String: NSImage] = [:]
    private static var localIcons: [String: (modified: Date?, image: NSImage)] = [:]

    /// Local files and folders get their real Finder icon (custom folder icons, apps and other bundles,
    /// links, executables), cached by path so scrolling and refreshes don't ask LaunchServices again for
    /// each row. An item whose date changed is asked again: a new custom folder icon changes the folder's.
    /// Remote files and those in an archive get the icon of their type, cached by extension.
    private static func icon(for item: FileItem) -> NSImage {
        if !item.url.needsLocalCopy {
            let path = item.url.path
            if let cached = localIcons[path], cached.modified == item.modified { return cached.image }
            if localIcons.count >= 4096 { localIcons.removeAll(keepingCapacity: true) }
            let img = NSWorkspace.shared.icon(forFile: path)
            localIcons[path] = (item.modified, img)
            return img
        }
        if item.isDirectory { return folderIcon }
        if item.isSymlink { return symlinkIcon }
        let ext = item.fileExtension.lowercased()
        if let cached = extensionIcons[ext] { return cached }
        if extensionIcons.count >= 512 { extensionIcons.removeAll(keepingCapacity: true) }
        let img = NSWorkspace.shared.icon(for: (ext.isEmpty ? nil : UTType(filenameExtension: ext)) ?? .data)
        extensionIcons[ext] = img
        return img
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier, withIcon: Bool) -> FileCellView {
        if let cell = table.makeView(withIdentifier: id, owner: nil) as? FileCellView { return cell }
        let cell = FileCellView()
        cell.identifier = id
        let tf = NSTextField(labelWithString: "")
        tf.lineBreakMode = .byTruncatingMiddle
        tf.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(tf)
        cell.textField = tf
        var constraints = [
            tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ]
        if withIcon {
            let iv = NSImageView()
            iv.imageScaling = .scaleProportionallyUpOrDown
            iv.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(iv)
            cell.imageView = iv
            constraints += [
                iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                iv.widthAnchor.constraint(equalToConstant: 16),
                iv.heightAnchor.constraint(equalToConstant: 16),
                tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6),
            ]
        } else {
            constraints.append(tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2))
        }
        NSLayoutConstraint.activate(constraints)
        return cell
    }
}
