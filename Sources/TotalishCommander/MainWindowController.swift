import AppKit
import os
import TotalishCore

final class MainWindowController: NSWindowController, NSWindowDelegate, PanelControllerDelegate {
    /// Each side has tabs; `left` and `right` are the ones shown.
    let leftSide: PanelSide
    let rightSide: PanelSide
    private(set) var activeSide: PanelSide
    var left: PanelController { leftSide.current }
    var right: PanelController { rightSide.current }
    var active: PanelController { activeSide.current }
    var inactive: PanelController { active === left ? right : left }
    /// Descriptions of running background work; the newest one is shown in the title bar.
    private var activities: [(id: UUID, text: String)] = []
    private let progressList = TransferProgressList()
    let commandBar = CommandBar()
    /// Copies and moves run one after the other; each has a row in `progressList`.
    let transfers = TransferQueue()
    private var started = false
    /// Where each remote machine was last browsed this session, so reopening it returns there.
    private var lastRemoteDirectory: [String: URL] = [:]
    /// Local copies of remote files downloaded for viewing, keyed by remote URL + size + date.
    private var remoteCopies: [String: URL] = [:]
    /// Remote files opened with F4, keyed by remote URL; saves are uploaded by `syncRemoteEdits`.
    private var remoteEdits: [URL: RemoteEdit] = [:]
    private var syncingEdits: Set<URL> = []
    private var editWatcher: Timer?
    /// The last multi-rename, for Undo. Forgotten when the app quits.
    private var lastMultiRename: (directory: URL, renames: [Rename])?
    /// A multi-rename or its undo is under way (dialog included): a second one has to wait.
    private var isMultiRenaming = false
    /// The comparison that Synchronize Folders is waiting for, for cancelling it: there is one at a time.
    var comparison: Task<Result<[DirectoryCompare.Entry], Error>, Never>?
    /// The find window (⌥F7), with the running search and the last results.
    let finder = FindFiles()
    /// Visited folders, ranked for Go to Folder. Kept in a plain-text file the user may edit,
    /// so it is re-read when its file stamp changes and written back asynchronously after changes.
    private var history = VisitHistory()
    private let historyFile: URL
    private var historyFileStamp: (mtime: Date?, size: Int64)?
    private var historyLoaded = false
    private var pendingHistoryWrites = 0
    private let historySaveQueue = DispatchQueue(label: "dev.totalish.commander.history", qos: .utility)
    private let historyAlive = OSAllocatedUnfairLock(initialState: true)
    /// The favorites (⌘D), in a plain-text file next to the visited folders.
    let favoritesFile: URL

    private enum Keys {
        static let hidden = "showHidden"
    }

    /// `historyFile` is only given by tests, which must not write the user's.
    init(historyFile: URL = .applicationSupportDirectory.appendingPathComponent("TotalishCommander/visited-folders.txt")) {
        self.historyFile = historyFile
        favoritesFile = historyFile.deletingLastPathComponent().appendingPathComponent("favorites.txt")
        let defaults = UserDefaults.standard
        let home = FileManager.default.homeDirectoryForCurrentUser
        leftSide = PanelSide(Self.restoredTabs(left: true, fallback: home))
        rightSide = PanelSide(Self.restoredTabs(left: false, fallback: home.appendingPathComponent("Downloads")))
        activeSide = leftSide

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "TotalishCommander"
        window.minSize = NSSize(width: 720, height: 400)
        window.backgroundColor = Theme.chrome
        window.titlebarAppearsTransparent = true // chrome runs up through the title bar
        window.setFrameAutosaveName("MainWindow")
        if !window.setFrameUsingName("MainWindow") { window.center() }
        super.init(window: window)
        window.delegate = self

        let showHidden = defaults.bool(forKey: Keys.hidden)
        for panel in leftSide.tabs + rightSide.tabs {
            panel.delegate = self
            panel.showHidden = showHidden
        }
        buildLayout(in: window)
        for side in [leftSide, rightSide] { side.onChange = { [weak self] in self?.saveTabs() } }
    }

    /// Lists both panels. Called after the window is visible, since listing may trigger a macOS privacy prompt.
    func start() {
        started = true
        left.navigate(to: left.directory)
        right.navigate(to: right.directory)
        setActive(left)
        window?.makeFirstResponder(left.table)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        historyAlive.withLock { $0 = false }
    }

    private func buildLayout(in window: NSWindow) {
        let split = NSStackView(views: [leftSide.view, rightSide.view])
        split.orientation = .horizontal
        split.distribution = .fillEqually
        split.spacing = 8

        let bar = FunctionKeyBar(items: [
            ("F3", "View", #selector(toggleQuickLook(_:))),
            ("F4", "Edit", #selector(editFile(_:))),
            ("F5", "Copy", #selector(copyFiles(_:))),
            ("F6", "Move", #selector(moveFiles(_:))),
            ("⇧F6", "Rename", #selector(renameFile(_:))),
            ("F7", "New Folder", #selector(makeDirectory(_:))),
            ("F8", "Delete", #selector(deleteFiles(_:))),
            ("⌥F1", "Left", #selector(chooseLeftLocation(_:))),
            ("⌥F2", "Right", #selector(chooseRightLocation(_:))),
            ("F9", "Terminal", #selector(openTerminal(_:))),
        ])
        commandBar.onCommit = { [weak self] in self?.runCommand($0) }

        let content = NSView()
        for v in [split, progressList, commandBar, bar] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: content.topAnchor, constant: 2),
            split.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            split.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            progressList.topAnchor.constraint(equalTo: split.bottomAnchor),
            progressList.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            progressList.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            commandBar.topAnchor.constraint(equalTo: progressList.bottomAnchor, constant: 8),
            commandBar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            commandBar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            bar.topAnchor.constraint(equalTo: commandBar.bottomAnchor, constant: 6),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
        ])
        window.contentView = content
    }

    private func setActive(_ panel: PanelController) {
        activeSide = side(of: panel)
        leftSide.isActive = activeSide === leftSide
        rightSide.isActive = activeSide === rightSide
        refreshQuickLook()
    }

    // MARK: - PanelControllerDelegate

    func panelDidBecomeActive(_ panel: PanelController) { setActive(panel) }

    func panelRequestsSwitch(_ panel: PanelController) {
        window?.makeFirstResponder(panel === left ? right.table : left.table)
    }

    func panelRequestsDelete(_ panel: PanelController) { deleteFiles(nil) }

    func panelDidChangeSort(_ panel: PanelController) { saveTabs() }

    func panelDidChangeDirectory(_ panel: PanelController) {
        // Only local folders are restored at launch; remote machines may be offline by then.
        saveTabs()
        side(of: panel).refresh() // the tab is named after its folder
        let dir = panel.directory
        // The inside of an archive is neither a visited folder nor restored, and neither are search results.
        guard !dir.isArchive, !dir.isSearch else { return }
        loadHistory()
        history.add(dir.displayPath)
        saveHistory()
        if dir.isRemote { lastRemoteDirectory[dir.host!] = dir }
    }

    /// Enter on a remote file: download a copy and open it with its default app.
    func panelRequestsOpenRemoteFile(_ panel: PanelController, _ item: FileItem) {
        if item.url.isRemote, Archive.isArchive(item.name) {
            return showError("Archives are browsed on this Mac only.\nCopy \(item.name) here (F5) and open it there.")
        }
        Task {
            do {
                NSWorkspace.shared.open(try await localCopy(of: item))
            } catch {
                showError("Cannot open \(item.url.displayPath):\n\(error.localizedDescription)")
            }
        }
    }

    func showError(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "TotalishCommander"
        alert.informativeText = message
        alert.runModal()
    }

    /// With Full Disk Access, System Settings can't help: then it's an ordinary error.
    func showAccessDenied(_ folder: URL, error: Error) {
        guard FullDiskAccess.isMissing else {
            return showError("Cannot open \(folder.path):\n\(error.localizedDescription)")
        }
        FullDiskAccess.showDenied(folder)
    }

    // MARK: - Window

    func windowDidBecomeKey(_ notification: Notification) {
        // Pick up changes made by other apps while we were in the background without blocking the UI.
        guard started, activities.isEmpty else { return }
        for panel in [left, right] where !panel.directory.isRemote { panel.reloadInBackground(keepSizes: true) }
    }

    // MARK: - Go to (⌥F1 / ⌥F2 / ⌘⇧G)

    @objc func chooseLeftLocation(_ sender: Any?) { chooseLocation(for: left) }
    @objc func chooseRightLocation(_ sender: Any?) { chooseLocation(for: right) }
    @objc func goToFolder(_ sender: Any?) { chooseLocation(for: active) }

    /// One picker for everything a panel can go to: This Mac, volumes and Tailscale machines,
    /// visited folders, and a typed path.
    private func chooseLocation(for panel: PanelController) {
        guard let window else { return }
        let side = panel === left ? "Left" : "Right"
        var places = localLocations()
        var existsCache: [String: Bool] = [:]
        loadHistory()
        let rows = { [weak self] (query: String) in
            self?.goToRows(for: query, in: panel, places: places, existsCache: &existsCache) ?? []
        }
        let picker = LocationPicker.show(on: window, title: "\(side) panel: go to",
                                         placeholder: "Filter, or type a path or host:/path",
                                         locations: rows(""), results: rows) { [weak self] choice in
            guard let self, let target = choice.target else { return }
            window.makeFirstResponder(panel.table)
            switch target {
            case .local(let url):
                panel.navigate(to: url)
            case .path(let input):
                var url = Location.parse(input, relativeTo: panel.directory)
                var focus: String?
                var isDir: ObjCBool = false
                if !url.isRemote, FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
                    focus = url.lastPathComponent // a file path jumps to its folder with the cursor on it
                    url = url.deletingLastPathComponent()
                }
                panel.navigate(to: url, focus: focus)
            case .remote(let host):
                if let last = lastRemoteDirectory[host] { panel.navigate(to: last); return }
                let activity = beginActivity("Connecting to \(host) …")
                Task {
                    let home = await Task.detached { Result { try SFTP.home(host: host) } }.value
                    self.endActivity(activity)
                    switch home {
                    case .success(let url): panel.navigate(to: url)
                    case .failure(let error): self.showError(error.localizedDescription)
                    }
                }
            }
        }
        // Query Tailscale off the main thread so spawning the CLI never delays opening the sheet.
        Task { [weak picker] in
            let peers = await Task.detached { Self.tailscaleLocations() }.value
            guard let picker else { return }
            places.append(contentsOf: peers)
            picker.refresh()
        }
    }

    private func localLocations() -> [PickerLocation] {
        let fm = FileManager.default
        var result = [PickerLocation(title: "This Mac", detail: Host.current().localizedName ?? "home folder",
                                     available: true, target: .local(fm.homeDirectoryForCurrentUser))]
        let volumes = fm.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey], options: [.skipHiddenVolumes]) ?? []
        for volume in volumes where volume.path != "/" {
            let name = (try? volume.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? volume.lastPathComponent
            result.append(PickerLocation(title: name, detail: volume.path, available: true, target: .local(volume)))
        }
        return result
    }

    private nonisolated static func tailscaleLocations() -> [PickerLocation] {
        do {
            return try Tailscale.peers().map { peer in
                PickerLocation(title: peer.host, detail: "\(peer.os) · Tailscale\(peer.online ? "" : " · offline")",
                               available: peer.online, target: .remote(host: peer.host))
            }
        } catch {
            return [PickerLocation(title: "Tailscale unavailable", detail: error.localizedDescription,
                                   available: false, target: nil)]
        }
    }

    // MARK: - Commands

    @objc func copyFiles(_ sender: Any?) { transfer(.copy) }
    @objc func moveFiles(_ sender: Any?) { transfer(.move) }

    private func transfer(_ kind: TransferKind) {
        let sources = active.selectedSources
        guard !sources.isEmpty else { return NSSound.beep() }
        if refusesChange(in: inactive) || refusesResults(in: inactive) || (kind == .move && refusesChange(in: active)) { return }
        let verb = kind == .copy ? "Copy" : "Move"
        let what = sources.count == 1 ? "\"\(sources[0].lastPathComponent)\"" : "\(sources.count) items"
        guard let input = Dialogs.prompt(title: "\(verb) \(what) to:", value: inactive.directory.displayPath + "/",
                                         confirm: verb) else { return }
        // The dialog shows the target panel's path, so read the input on that panel's machine:
        // "/Users/…" typed while the active panel is remote still means this Mac when the target is local.
        transfer(kind, sources, to: Location.parse(input, relativeTo: inactive.directory), from: origin)
    }

    /// Copies or moves `sources` to `destination` in the transfer queue, after asking about the files that
    /// exist there. `origin` is the tabs it was started in: they may be others by the time the plan is made.
    func transfer(_ kind: TransferKind, _ sources: [URL], to destination: URL, from origin: Origin) {
        let what = sources.count == 1 ? "\"\(sources[0].lastPathComponent)\"" : "\(sources.count) items"
        Task {
            // Planning may need the network (does the target exist? what would be overwritten?).
            let checking = beginActivity("Checking \(destination.displayPath) …")
            let prepared = await Task.detached {
                Result { () throws -> ([(source: URL, target: URL)], [Conflict]) in
                    let plan = try Transfers.plan(sources: sources, destination: destination)
                    return (plan, try Transfers.conflicts(in: plan))
                }
            }.value
            endActivity(checking)
            guard case .success(let (plan, conflicts)) = prepared else {
                if case .failure(let error) = prepared { showError(error.localizedDescription) }
                return
            }
            guard let choices = Transfers.resolve(conflicts, ask: Dialogs.askConflict) else { return }
            enqueue(kind, plan: plan, choices: choices,
                    title: "\(kind == .copy ? "Copying" : "Moving") \(what) to \(destination.displayPath) …", from: origin)
        }
    }

    /// Runs `plan` as a job in the transfer queue: it starts when the jobs before it are done or paused,
    /// and has its own progress row with Pause and Cancel. Existing files are handled per `choices`
    /// (by target, see `Transfers.conflicts` and `Transfers.resolve`); any that only turn up while the
    /// job waits or runs are skipped and reported. `origin` is the tabs it was started in, when those
    /// may no longer be the shown ones.
    func enqueue(_ kind: TransferKind, plan: Transfers.Plan, choices: [URL: ConflictChoice] = [:], title: String,
                 from origin: Origin? = nil) {
        enqueue(title: title, from: origin) { progress in
            Transfers.transfer(kind, plan: plan, policy: .skip, choices: choices, progress: progress)
        }
    }

    /// Runs `work` as a job in the transfer queue, see above; it must follow the progress it is given.
    func enqueue(title: String, from origin: Origin? = nil,
                 work: @escaping @Sendable (TransferProgress) -> [TransferError]) {
        let activity = beginActivity(title)
        let origin = origin ?? self.origin
        var queued: TransferQueue.Job?
        let job = transfers.add(work, completion: { [weak self] errors in
            guard let self, let queued else { return }
            endActivity(activity)
            progressList.finish(queued)
            if queued.started { finish(errors, from: origin) } // cancelled before it ran: nothing changed
        })
        queued = job
        progressList.add(title: title, job: job, queue: transfers)
    }

    /// F4: open the file under the cursor in the default plain-text editor, whatever its type.
    /// Remote files are edited through a local copy whose saves are uploaded back.
    @objc func editFile(_ sender: Any?) {
        guard let item = active.cursorItem, !item.isDirectory else { return NSSound.beep() }
        if refusesChange(in: active) { return }
        if item.url.isRemote {
            editRemote(item.url)
        } else {
            openInEditor(item.url)
        }
    }

    private func openInEditor(_ url: URL) {
        guard let editor = NSWorkspace.shared.urlForApplication(toOpen: .plainText) else {
            return showError("No default text editor found.")
        }
        NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let error else { return }
            Task { @MainActor in self.showError("Cannot open \(url.lastPathComponent):\n\(error.localizedDescription)") }
        }
    }

    /// ⇧F4: ask for a name, create that file empty unless it exists, and open it like F4.
    @objc func newFile(_ sender: Any?) {
        if refusesChange(in: active) || refusesResults(in: active) { return }
        // The name under the cursor is offered, as in Total Commander: Return edits that file, another name a new one.
        let suggestion = active.cursorItem.flatMap { $0.isDirectory || $0.isParentLink ? nil : $0.name } ?? ""
        guard let name = Dialogs.prompt(title: "New file:", value: suggestion, confirm: "Edit"), !name.isEmpty else { return }
        createFile(name) { [weak self] url in
            if url.isRemote { self?.editRemote(url) } else { self?.openInEditor(url) }
        }
    }

    /// Creates the file `name` (as typed: `a/b.txt` creates the folder too, like F7) in the active panel's
    /// folder, puts the cursor on it and hands it to `open`. A file that exists is only handed on.
    func createFile(_ name: String, open: @escaping (URL) -> Void) {
        // "a/" is a folder: F7 creates those.
        guard !name.hasSuffix("/") else { return showError("\"\(name)\" is the name of a folder, not of a file.") }
        let url = Location.parse(name, relativeTo: active.directory)
        let focus = active.directory.entry(towards: url)
        let activity = beginActivity("Creating \(url.displayPath) …")
        let origin = origin
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try Transfers.makeFile(url) } }.value
            endActivity(activity)
            switch result {
            case .success(true):
                finish([], focus: focus, from: origin)
                open(url)
            case .success(false):
                // Nothing changed: the marks stay, the cursor goes to the file. Where upper and lower case
                // are one, that file may be listed in other case than was typed.
                let names = origin.active?.items.map(\.title) ?? []
                let listed = focus.flatMap { typed in
                    names.contains(typed) ? typed : names.first { $0.caseInsensitiveCompare(typed) == .orderedSame }
                }
                origin.active?.reload(focus: listed ?? focus)
                open(url)
            case .failure(let error):
                finish([TransferError(source: url, message: error.localizedDescription)], from: origin)
            }
        }
    }

    @objc func renameFile(_ sender: Any?) {
        guard let item = active.cursorItem, !item.isParentLink else { return NSSound.beep() }
        if refusesChange(in: active) { return }
        let baseLength = (item.isDirectory ? item.name : item.baseName).utf16.count
        guard let newName = Dialogs.prompt(title: "Rename \"\(item.name)\" to:", value: item.name,
                                           selection: NSRange(location: 0, length: baseLength), confirm: "Rename"),
              newName != item.name, !newName.isEmpty else { return }
        // In search results the new name is read in the folder the file is in, not the one that was searched.
        let folder = active.directory.isSearch ? item.url.parentDirectory ?? active.directory : active.directory
        let target = Location.parse(newName, relativeTo: folder)
        let focus = target.parentDirectory == active.directory ? target.lastPathComponent : nil
        run("Renaming \"\(item.name)\" …", focus: focus) {
            do {
                return Transfers.transfer(.move, plan: try Transfers.plan(sources: [item.url], destination: target),
                                          policy: .skip)
            } catch {
                return [TransferError(source: item.url, message: error.localizedDescription)]
            }
        }
    }

    @objc func makeDirectory(_ sender: Any?) {
        if refusesChange(in: active) || refusesResults(in: active) { return }
        guard let name = Dialogs.prompt(title: "New folder:", value: "", confirm: "Create"), !name.isEmpty else { return }
        let url = Location.parse(name, relativeTo: active.directory)
        // For nested paths like "a/b", focus the first component.
        let focus = name.hasPrefix("/") ? nil : name.split(separator: "/").first.map(String.init)
        run("Creating \(url.displayPath) …", focus: focus) {
            do {
                try Transfers.makeDirectory(url)
                return []
            } catch {
                return [TransferError(source: url, message: error.localizedDescription)]
            }
        }
    }

    @objc func deleteFiles(_ sender: Any?) {
        let sources = active.selectedSources
        guard !sources.isEmpty else { return NSSound.beep() }
        if refusesChange(in: active) { return }
        let what = sources.count == 1 ? "\"\(sources[0].lastPathComponent)\"" : "\(sources.count) items"
        if let host = sources.first(where: \.isRemote)?.host {
            guard Dialogs.confirm(title: "Permanently delete \(what) on \(host)?",
                                  message: "Remote machines have no Trash. This can't be undone.",
                                  confirm: "Delete", destructive: true) else { return }
            run("Deleting \(what) on \(host) …") { Transfers.delete(sources) }
        } else {
            guard Dialogs.confirm(title: "Move \(what) to the Trash?", confirm: "Move to Trash") else { return }
            run("Moving \(what) to Trash …") { Transfers.delete(sources) }
        }
    }

    /// ⌘.: stop the search, the comparison and the folder-size calculations, else cancel the most recently
    /// started copy/move, else the newest command-bar command.
    @objc func cancelTransfer(_ sender: Any?) {
        // In the find window ⌘. is for the search alone, also when that has just ended: the transfer
        // behind the window is not what the key was meant for.
        if finder.hasKeyboard { return _ = cancelSearch() }
        // The comparison and the folder-size calculations go first: they are what the title bar says ⌘. cancels.
        // So does a search, the cheapest work to stop.
        let stopped = [cancelSearch(), cancelComparison(), cancelFolderSizes()]
        if stopped.contains(true) || transfers.cancelNewest() { return }
        // A cancelled transfer that is still winding down keeps ⌘. to itself: other work is only
        // cancelled when there are no transfers at all.
        if !transfers.jobs.isEmpty || !cancelCommand() { NSSound.beep() }
    }

    @objc func markAll(_ sender: Any?) { active.markAll() }
    @objc func unmarkAll(_ sender: Any?) { active.clearMarks() }

    @objc func sortByName(_ sender: Any?) { active.sort(by: .name) }
    @objc func sortByExtension(_ sender: Any?) { active.sort(by: .ext) }
    @objc func sortBySize(_ sender: Any?) { active.sort(by: .size) }
    @objc func sortByDate(_ sender: Any?) { active.sort(by: .date) }

    @objc func refresh(_ sender: Any?) {
        left.reload()
        right.reload()
    }

    @objc func toggleHidden(_ sender: Any?) {
        let show = !left.showHidden
        UserDefaults.standard.set(show, forKey: Keys.hidden)
        for panel in leftSide.tabs + rightSide.tabs {
            panel.showHidden = show
            // Background tabs never listed get the setting when shown; the shown ones are listed again,
            // which also retries one whose folder could not be listed.
            if panel.isListed || panel === left || panel === right { panel.reload() }
        }
    }

    /// Rows for the go-to picker: the places matching the query, then the visited folders matching it
    /// (zoxide-style, best first), and the typed path itself, which leads when it is clearly a path or exists.
    /// A typed local path that doesn't exist gets no row.
    private func goToRows(for query: String, in panel: PanelController, places: [PickerLocation],
                          existsCache: inout [String: Bool]) -> [PickerLocation] {
        let fm = FileManager.default
        let input = query.trimmingCharacters(in: .whitespaces)
        let current = panel.directory.displayPath

        var stale: [String] = []
        var rows = input.isEmpty ? places : places.filter {
            $0.title.localizedCaseInsensitiveContains(input) || $0.detail.localizedCaseInsensitiveContains(input)
        }
        let placeCount = rows.count
        for path in history.matches(input) where path != current && rows.count < placeCount + 50 {
            let url = Location.parse(path, relativeTo: panel.directory)
            let ok: Bool
            if url.isRemote {
                ok = true
            } else if let cached = existsCache[url.path] {
                ok = cached
            } else {
                let present = fm.fileExists(atPath: url.path)
                existsCache[url.path] = present
                ok = present
            }
            guard ok else { stale.append(path); continue }
            rows.append(PickerLocation(title: url.lastPathComponent,
                                       detail: url.isRemote ? path : (path as NSString).abbreviatingWithTildeInPath,
                                       available: true, target: .path(path)))
        }
        if !stale.isEmpty {
            stale.forEach { history.remove($0) }
            saveHistory()
        }
        guard !input.isEmpty else { return rows }

        let url = Location.parse(input, relativeTo: panel.directory)
        let exists = !url.isRemote && fm.fileExists(atPath: url.path)
        guard url.isRemote || exists else { return rows } // a local path that isn't there is no row
        let typed = PickerLocation(title: input, detail: "typed path → \(url.displayPath)",
                                   available: true, target: .path(input))
        let namesHost = Location.parse(input, relativeTo: URL(fileURLWithPath: "/")).isRemote
        let isExplicit = namesHost || ["/", "~", "."].contains(input.prefix(1))
        return isExplicit || exists ? [typed] + rows : rows + [typed]
    }

    private func currentHistoryStamp() -> (mtime: Date?, size: Int64)? { Self.stamp(of: historyFile) }

    private nonisolated static func stamp(of file: URL) -> (mtime: Date?, size: Int64)? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path) else { return nil }
        return (attrs[.modificationDate] as? Date, (attrs[.size] as? NSNumber)?.int64Value ?? 0)
    }

    private func loadHistory() {
        guard pendingHistoryWrites == 0 else { return }
        let stamp = currentHistoryStamp()
        if historyLoaded, historyFileStamp?.mtime == stamp?.mtime, historyFileStamp?.size == stamp?.size { return }
        history = VisitHistory(text: (try? String(contentsOf: historyFile, encoding: .utf8)) ?? "")
        historyFileStamp = stamp
        historyLoaded = true
    }

    private func saveHistory(sync: Bool = false) {
        let text = history.text
        let file = historyFile
        let alive = historyAlive
        if sync {
            let written = historySaveQueue.sync { Self.writeHistory(text, to: file, alive: alive) }
            if let written { historyFileStamp = written }
            return
        }
        pendingHistoryWrites += 1
        historySaveQueue.async { [weak self] in
            // The stamp of this very write: an edit the user saves later must not pass for it.
            let written = Self.writeHistory(text, to: file, alive: alive)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pendingHistoryWrites -= 1
                if let written { self.historyFileStamp = written }
            }
        }
    }

    /// Waits for the visited folders still being written, so quitting right after a visit keeps it.
    func flushHistory() {
        historySaveQueue.sync {}
    }

    /// Writes the history; returns the file's stamp right after the write, nil when nothing was written.
    private nonisolated static func writeHistory(_ text: String, to file: URL,
                                                 alive: OSAllocatedUnfairLock<Bool>) -> (mtime: Date?, size: Int64)? {
        guard alive.withLock({ $0 }) else { return nil }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
            return stamp(of: file)
        } catch {
            NSLog("Cannot save visited folders: \(error.localizedDescription)")
            return nil
        }
    }

    @objc func editVisitedFolders(_ sender: Any?) {
        loadHistory()
        saveHistory(sync: true) // make sure the file exists before opening it
        openInEditor(historyFile)
    }

    @objc func goHome(_ sender: Any?) {
        active.navigate(to: FileManager.default.homeDirectoryForCurrentUser)
    }

    @objc func syncOtherPanel(_ sender: Any?) {
        inactive.navigate(to: active.directory)
    }

    // MARK: - Helpers

    func beginActivity(_ description: String) -> UUID {
        let id = UUID()
        activities.append((id, description))
        window?.subtitle = description
        return id
    }

    func endActivity(_ id: UUID) {
        activities.removeAll { $0.id == id }
        window?.subtitle = activities.last?.text ?? ""
    }

    /// Runs a file operation off the main thread, then refreshes both panels and reports errors.
    /// `focus` puts the active panel's cursor on that name afterwards.
    private func run(_ description: String, focus: String? = nil, _ work: @escaping @Sendable () -> [TransferError]) {
        let activity = beginActivity(description)
        let origin = origin
        Task {
            let errors = await Task.detached(priority: .userInitiated, operation: work).value
            endActivity(activity)
            finish(errors, focus: focus, from: origin)
        }
    }

    /// After a file operation: shows what changed in both panels and reports errors. The marks that go
    /// and the cursor that moves to `focus` are those of the tabs it was started in (`origin`), also
    /// when other tabs are shown by now.
    func finish(_ errors: [TransferError], focus: String? = nil, from origin: Origin) {
        origin.active?.clearVisibleMarks()
        origin.other?.clearVisibleMarks()
        origin.active?.reload(focus: focus)
        // The target tab also when it is in the background: a remote one is not listed again when it is picked.
        if let other = origin.other, other !== left, other !== right { other.reload() }
        for panel in [left, right] where panel !== origin.active { panel.reload() }
        report(errors)
    }

    /// Downloads a remote file, or unpacks one from an archive, for viewing (cached while it hasn't changed).
    func localCopy(of item: FileItem) async throws -> URL {
        if let cached = cachedLocalCopy(of: item) { return cached }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TotalishCommander-view/\(UUID().uuidString)")
        let local = folder.appendingPathComponent(item.name)
        let activity = beginActivity("\(item.url.isArchive ? "Unpacking" : "Downloading") \(item.name) …")
        defer { endActivity(activity) }
        try await Task.detached {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if item.url.isArchive { try Archive.extract(item.url, to: local) } else { try SFTP.download(item.url, to: local) }
        }.value
        remoteCopies[Self.copyKey(item)] = local
        return local
    }

    func cachedLocalCopy(of item: FileItem) -> URL? {
        guard let cached = remoteCopies[Self.copyKey(item)], FileManager.default.fileExists(atPath: cached.path) else { return nil }
        return cached
    }

    private static func copyKey(_ item: FileItem) -> String {
        "\(item.url.absoluteString)|\(item.size)|\(item.modified?.timeIntervalSince1970 ?? 0)"
    }

    private func report(_ errors: [TransferError]) {
        guard !errors.isEmpty else { return }
        let lines = errors.prefix(15).map(\.description)
        let more = errors.count > 15 ? "\n…and \(errors.count - 15) more" : ""
        showError(lines.joined(separator: "\n") + more)
    }
}

// MARK: - Editing remote files (F4)

extension MainWindowController {
    private func editRemote(_ url: URL) {
        // Already open: bring the same copy back instead of downloading over unsaved work.
        if let edit = remoteEdits[url], edit.isAlive { return openInEditor(edit.local) }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TotalishCommander-edit/\(UUID().uuidString)")
        let activity = beginActivity("Downloading \(url.lastPathComponent) for editing …")
        Task {
            let result = await Task.detached { Result { try RemoteEdit(remote: url, folder: folder) } }.value
            endActivity(activity)
            switch result {
            case .success(let edit):
                remoteEdits[url] = edit
                watchRemoteEdits()
                openInEditor(edit.local)
            case .failure(let error):
                showError("Cannot download \(url.displayPath):\n\(error.localizedDescription)")
            }
        }
    }

    /// Checks the local copies once a second; a save triggers an upload.
    private func watchRemoteEdits() {
        guard editWatcher == nil else { return }
        editWatcher = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncRemoteEdits() }
        }
    }

    private func syncRemoteEdits() {
        for (url, edit) in remoteEdits where !syncingEdits.contains(url) {
            guard edit.isAlive else {
                remoteEdits[url] = nil
                continue
            }
            guard edit.hasLocalChanges else { continue }
            syncingEdits.insert(url)
            upload(edit, force: false)
        }
    }

    private func upload(_ edit: RemoteEdit, force: Bool) {
        let name = edit.remote.lastPathComponent, host = edit.remote.host ?? ""
        let activity = beginActivity("Saving \(name) to \(host) …")
        Task {
            let result = await Task.detached { Result { try edit.sync(force: force) } }.value
            endActivity(activity)
            switch result {
            case .success(.remoteChanged):
                if Dialogs.confirm(title: "\(name) changed on \(host) since you opened it.",
                                   message: "Overwrite it with your version? Choosing Cancel keeps the version on \(host); "
                                       + "your next save will ask again.",
                                   confirm: "Overwrite", destructive: true) {
                    return upload(edit, force: true) // still marked as syncing
                }
                edit.skipCurrentChanges()
            case .success(.uploaded):
                // Every tab on that folder: a remote one in the background is not refreshed when it is shown again.
                for panel in leftSide.tabs + rightSide.tabs where panel.directory == edit.remote.parentDirectory {
                    panel.reload()
                }
            case .success(.unchanged):
                break
            case .failure(let error):
                // Don't retry every second; the next save tries again.
                edit.skipCurrentChanges()
                showError("Cannot save \(name) to \(host):\n\(error.localizedDescription)\n\n"
                          + "Your changes are kept in \(edit.local.path). Save again to retry.")
            }
            syncingEdits.remove(edit.remote)
        }
    }
}

// MARK: - Multi-rename (⌃M) and its undo (⌘Z)

extension MainWindowController {
    /// Renames the marked files (or the file under the cursor) by a rule, after a preview.
    @objc func multiRename(_ sender: Any?) {
        // The folder and its files as they are now: the panel may show something else once the dialog closes.
        let directory = active.directory
        let sources = Set(active.selectedSources)
        let items = active.items.filter { sources.contains($0.url) }
        guard !isMultiRenaming, !items.isEmpty else { return NSSound.beep() }
        if refusesChange(in: active) || refusesResults(in: active) { return }
        isMultiRenaming = true
        let origin = origin
        let activity = beginActivity("Listing \(directory.displayPath) …")
        Task {
            // The panel may hide files or be out of date; the preview checks against the folder itself.
            let listing = await Task.detached { Result { try MultiRename.existingNames(in: directory) } }.value
            endActivity(activity)
            switch listing {
            case .success(let existing):
                if let renames = MultiRenameDialog.run(items: items, existing: existing), !renames.isEmpty {
                    return multiRename(renames, in: directory, undoing: false, from: origin) // still marked as under way
                }
            case .failure(let error):
                showError(error.localizedDescription)
            }
            isMultiRenaming = false
        }
    }

    @objc func undoMultiRename(_ sender: Any?) {
        guard !isMultiRenaming, let last = lastMultiRename else { return NSSound.beep() }
        isMultiRenaming = true
        multiRename(last.renames.map { Rename(from: $0.to, to: $0.from) }, in: last.directory, undoing: true, from: origin)
    }

    private func multiRename(_ renames: [Rename], in directory: URL, undoing: Bool, from origin: Origin) {
        let what = renames.count == 1 ? "\"\(renames[0].from)\"" : "\(renames.count) items"
        let activity = beginActivity(undoing ? "Undoing the rename of \(what) …" : "Renaming \(what) …")
        Task {
            let result = await Task.detached { Result { try MultiRename.perform(renames, in: directory) } }.value
            endActivity(activity)
            isMultiRenaming = false
            switch result {
            case .success:
                lastMultiRename = undoing ? nil : (directory, renames)
                // Like the other file operations: marks on entries the quick filter hides stay.
                finish([], focus: origin.active?.directory == directory ? renames.first?.to : nil, from: origin)
            case .failure(let error):
                // A failed batch is rolled back, so the marks stay and the last successful one can still be undone.
                active.reload()
                inactive.reload()
                showError(error.localizedDescription)
            }
        }
    }
}

// MARK: - Menu validation

/// The one place where menu items are disabled, relabelled or checked; every feature adds its case here.
/// The command palette (⌘K) shows the result, so add a case rather than only beeping in the action.
extension MainWindowController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        // While the find window has the keyboard, the keys of the panel commands don't reach the panel behind it.
        if finder.hasKeyboard, !isFindCommand(menuItem.action) { return false }
        // Inside an archive and in search results some commands could only refuse (`refusesChange`, `refusesResults`).
        func applies(_ command: FileCommand) -> Bool { command.applies(in: active.directory, other: inactive.directory) }
        switch menuItem.action {
        case #selector(toggleQuickLook(_:)):
            return canToggleQuickLook
        case #selector(copyFiles(_:)):
            return applies(.copy) && active.hasSelectedSources
        case #selector(moveFiles(_:)):
            return applies(.move) && active.hasSelectedSources
        case #selector(deleteFiles(_:)):
            // There is no Trash over SFTP, also not for the results of a search on a remote machine.
            menuItem.title = active.directory.diskFolder.isRemote ? "Delete Permanently…" : "Move to Trash…"
            return applies(.delete) && active.hasSelectedSources
        case #selector(editFile(_:)):
            return applies(.edit) && active.cursorItem.map { !$0.isDirectory } ?? false
        case #selector(renameFile(_:)):
            return applies(.rename) && active.cursorItem.map { !$0.isParentLink } ?? false
        case #selector(makeDirectory(_:)):
            return applies(.newFolder)
        case #selector(newFile(_:)):
            return applies(.newFile)
        case #selector(showCommandPalette(_:)):
            return window?.attachedSheet == nil
        case #selector(clearFilter(_:)):
            // Clear Filter needs a filter (or its field, while one is being typed).
            return !active.filterField.isHidden
        case #selector(chooseTerminalApp(_:)):
            return validateTerminalApp(menuItem)
        case #selector(multiRename(_:)):
            return applies(.multiRename) && !isMultiRenaming && active.hasSelectedSources
        case #selector(undoMultiRename(_:)):
            return !isMultiRenaming && lastMultiRename != nil
        case #selector(pauseOrResumeTransfer(_:)):
            let resumes = transfers.pausable == nil && transfers.resumable != nil
            menuItem.title = resumes ? "Resume Transfer" : "Pause Transfer"
            return resumes || transfers.pausable != nil
        case #selector(cancelTransfer(_:)) where finder.hasKeyboard:
            menuItem.title = "Stop Search" // all that ⌘. does in the find window
            return isSearching
        case #selector(cancelTransfer(_:)):
            // ⌘. goes to the search, the comparison and the size calculations first, and the item says so.
            menuItem.title = isSearching ? "Stop Search" : comparison != nil ? "Stop Comparing Folders"
                : isCalculatingFolderSizes ? "Stop Folder Sizes" : "Cancel Transfer"
            return isSearching || comparison != nil || isCalculatingFolderSizes || !transfers.jobs.isEmpty
                || !commandBar.running.isEmpty
        case #selector(findFiles(_:)):
            return !active.directory.isArchive // the inside of an archive is not searched
        case #selector(feedResultsToPanel(_:)):
            return hasSearchResults
        case #selector(calculateFolderSizes(_:)):
            return !visibleFolders.isEmpty
        case #selector(compareFolders(_:)), #selector(synchronizeFolders(_:)):
            return canCompareFolders
        case #selector(showFavorites(_:)), #selector(addFavorite(_:)), #selector(removeFavorite(_:)):
            return validateFavorites(menuItem)
        case #selector(packFiles(_:)):
            return applies(.pack) && active.hasSelectedSources
        case #selector(newTab(_:)), #selector(closeTab(_:)), #selector(nextTab(_:)), #selector(previousTab(_:)),
             #selector(toggleTabLock(_:)):
            if menuItem.action == #selector(toggleTabLock(_:)) {
                menuItem.title = active.isLocked ? "Unlock Tab" : "Lock Tab"
            }
            // Not under the go-to sheet: it was opened for the tab that is shown, and goes there.
            guard window?.attachedSheet == nil else { return false }
            // The last tab of a panel stays.
            return menuItem.action == #selector(newTab(_:)) || menuItem.action == #selector(toggleTabLock(_:))
                || activeSide.tabs.count > 1
        default:
            return true
        }
    }
}
