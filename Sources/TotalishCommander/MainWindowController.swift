import AppKit
import TotalishCore

final class MainWindowController: NSWindowController, NSWindowDelegate, PanelControllerDelegate {
    let left: PanelController
    let right: PanelController
    private(set) var active: PanelController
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
    /// Visited folders, ranked for Go to Folder. Kept in a plain-text file the user may edit,
    /// so it is re-read before every use and written back after every change.
    private var history = VisitHistory()
    private let historyFile = URL.applicationSupportDirectory
        .appendingPathComponent("TotalishCommander/visited-folders.txt")

    private enum Keys {
        static let left = "leftPath", right = "rightPath", hidden = "showHidden"
        static let leftSort = "leftSort", rightSort = "rightSort"
    }

    init() {
        let defaults = UserDefaults.standard
        func restored(_ key: String, _ fallback: URL) -> URL {
            guard let path = defaults.string(forKey: key), FileManager.default.fileExists(atPath: path) else { return fallback }
            return URL(fileURLWithPath: path)
        }
        func restoredSort(_ key: String) -> FileSortOrder {
            defaults.string(forKey: key).flatMap(FileSortOrder.init(storageValue:)) ?? .default
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        left = PanelController(directory: restored(Keys.left, home), sortOrder: restoredSort(Keys.leftSort))
        right = PanelController(directory: restored(Keys.right, home.appendingPathComponent("Downloads")),
                                sortOrder: restoredSort(Keys.rightSort))
        active = left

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
        for panel in [left, right] {
            panel.delegate = self
            panel.showHidden = showHidden
        }
        buildLayout(in: window)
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

    private func buildLayout(in window: NSWindow) {
        let split = NSStackView(views: [left.view, right.view])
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
        active = panel
        left.isActive = panel === left
        right.isActive = panel === right
        refreshQuickLook()
    }

    // MARK: - PanelControllerDelegate

    func panelDidBecomeActive(_ panel: PanelController) { setActive(panel) }

    func panelRequestsSwitch(_ panel: PanelController) {
        window?.makeFirstResponder(panel === left ? right.table : left.table)
    }

    func panelRequestsDelete(_ panel: PanelController) { deleteFiles(nil) }

    func panelDidChangeSort(_ panel: PanelController) {
        UserDefaults.standard.set(panel.sortOrder.storageValue, forKey: panel === left ? Keys.leftSort : Keys.rightSort)
    }

    func panelDidChangeDirectory(_ panel: PanelController) {
        let dir = panel.directory
        guard !dir.isArchive else { return } // the inside of an archive is neither a visited folder nor restored
        loadHistory()
        history.add(dir.displayPath)
        saveHistory()
        if dir.isRemote {
            lastRemoteDirectory[dir.host!] = dir
        } else {
            // Only local folders are restored at launch; remote machines may be offline by then.
            UserDefaults.standard.set(dir.path, forKey: panel === left ? Keys.left : Keys.right)
        }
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

    // MARK: - Window

    func windowDidBecomeKey(_ notification: Notification) {
        // Pick up changes made by other apps while we were in the background (local folders only: cheap).
        guard started, activities.isEmpty else { return }
        for panel in [left, right] where !panel.directory.isRemote { panel.reload(keepSizes: true) }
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
        let places = locations() // asks Tailscale, so only once per picker
        loadHistory()
        let rows = { [weak self] (query: String) in self?.goToRows(for: query, in: panel, places: places) ?? [] }
        LocationPicker.show(on: window, title: "\(side) panel: go to",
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
    }

    private func locations() -> [PickerLocation] {
        let fm = FileManager.default
        var result = [PickerLocation(title: "This Mac", detail: Host.current().localizedName ?? "home folder",
                                     available: true, target: .local(fm.homeDirectoryForCurrentUser))]
        let volumes = fm.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey], options: [.skipHiddenVolumes]) ?? []
        for volume in volumes where volume.path != "/" {
            let name = (try? volume.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? volume.lastPathComponent
            result.append(PickerLocation(title: name, detail: volume.path, available: true, target: .local(volume)))
        }
        do {
            for peer in try Tailscale.peers() {
                result.append(PickerLocation(title: peer.host, detail: "\(peer.os) · Tailscale\(peer.online ? "" : " · offline")",
                                             available: peer.online, target: .remote(host: peer.host)))
            }
        } catch {
            result.append(PickerLocation(title: "Tailscale unavailable", detail: error.localizedDescription,
                                         available: false, target: nil))
        }
        return result
    }

    // MARK: - Commands

    @objc func copyFiles(_ sender: Any?) { transfer(.copy) }
    @objc func moveFiles(_ sender: Any?) { transfer(.move) }

    private func transfer(_ kind: TransferKind) {
        let sources = active.selectedSources
        guard !sources.isEmpty else { return NSSound.beep() }
        if refusesChange(in: inactive) || (kind == .move && refusesChange(in: active)) { return }
        let verb = kind == .copy ? "Copy" : "Move"
        let what = sources.count == 1 ? "\"\(sources[0].lastPathComponent)\"" : "\(sources.count) items"
        guard let input = Dialogs.prompt(title: "\(verb) \(what) to:", value: inactive.directory.displayPath + "/",
                                         confirm: verb) else { return }
        // The dialog shows the target panel's path, so read the input on that panel's machine:
        // "/Users/…" typed while the active panel is remote still means this Mac when the target is local.
        let destination = Location.parse(input, relativeTo: inactive.directory)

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
                    title: "\(kind == .copy ? "Copying" : "Moving") \(what) to \(destination.displayPath) …")
        }
    }

    /// Runs `plan` as a job in the transfer queue: it starts when the jobs before it are done or paused,
    /// and has its own progress row with Pause and Cancel. Existing files are handled per `choices`
    /// (by target, see `Transfers.conflicts` and `Transfers.resolve`); any that only turn up while the
    /// job waits or runs are skipped and reported.
    func enqueue(_ kind: TransferKind, plan: Transfers.Plan, choices: [URL: ConflictChoice] = [:], title: String) {
        enqueue(title: title) { progress in
            Transfers.transfer(kind, plan: plan, policy: .skip, choices: choices, progress: progress)
        }
    }

    /// Runs `work` as a job in the transfer queue, see above; it must follow the progress it is given.
    func enqueue(title: String, work: @escaping @Sendable (TransferProgress) -> [TransferError]) {
        let activity = beginActivity(title)
        var queued: TransferQueue.Job?
        let job = transfers.add(work, completion: { [weak self] errors in
            guard let self, let queued else { return }
            endActivity(activity)
            progressList.finish(queued)
            if queued.started { finish(errors) } // cancelled before it ran: nothing changed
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
            editRemote(item)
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

    @objc func renameFile(_ sender: Any?) {
        guard let item = active.cursorItem, !item.isParentLink else { return NSSound.beep() }
        if refusesChange(in: active) { return }
        let baseLength = (item.isDirectory ? item.name : item.baseName).utf16.count
        guard let newName = Dialogs.prompt(title: "Rename \"\(item.name)\" to:", value: item.name,
                                           selection: NSRange(location: 0, length: baseLength), confirm: "Rename"),
              newName != item.name, !newName.isEmpty else { return }
        let target = Location.parse(newName, relativeTo: active.directory)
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
        if refusesChange(in: active) { return }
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

    /// ⌘.: stop the comparison and the folder-size calculations, else cancel the most recently started
    /// copy/move, else the newest command-bar command.
    @objc func cancelTransfer(_ sender: Any?) {
        // The comparison and the folder-size calculations go first: they are what the title bar says ⌘. cancels.
        let stopped = [cancelComparison(), cancelFolderSizes()]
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
        for panel in [left, right] {
            panel.showHidden = show
            panel.reload()
        }
    }

    /// Rows for the go-to picker: the places matching the query, then the visited folders matching it
    /// (zoxide-style, best first), and the typed path itself, which leads when it is clearly a path or exists.
    private func goToRows(for query: String, in panel: PanelController, places: [PickerLocation]) -> [PickerLocation] {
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
            guard url.isRemote || fm.fileExists(atPath: url.path) else { stale.append(path); continue }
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
        let typed = PickerLocation(title: input, detail: "typed path → \(url.displayPath)",
                                   available: url.isRemote || exists, target: .path(input))
        let namesHost = Location.parse(input, relativeTo: URL(fileURLWithPath: "/")).isRemote
        let isExplicit = namesHost || ["/", "~", "."].contains(input.prefix(1))
        return isExplicit || exists ? [typed] + rows : rows + [typed]
    }

    private func loadHistory() {
        history = VisitHistory(text: (try? String(contentsOf: historyFile, encoding: .utf8)) ?? "")
    }

    private func saveHistory() {
        do {
            try FileManager.default.createDirectory(at: historyFile.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try history.text.write(to: historyFile, atomically: true, encoding: .utf8)
        } catch {
            NSLog("Cannot save visited folders: \(error.localizedDescription)")
        }
    }

    @objc func editVisitedFolders(_ sender: Any?) {
        loadHistory()
        saveHistory() // make sure the file exists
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
        Task {
            let errors = await Task.detached(priority: .userInitiated, operation: work).value
            endActivity(activity)
            finish(errors, focus: focus)
        }
    }

    /// After a file operation: shows what changed in both panels and reports errors.
    private func finish(_ errors: [TransferError], focus: String? = nil) {
        left.clearVisibleMarks()
        right.clearVisibleMarks()
        active.reload(focus: focus)
        inactive.reload()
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
    private func editRemote(_ item: FileItem) {
        // Already open: bring the same copy back instead of downloading over unsaved work.
        if let edit = remoteEdits[item.url], edit.isAlive { return openInEditor(edit.local) }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TotalishCommander-edit/\(UUID().uuidString)")
        let activity = beginActivity("Downloading \(item.name) for editing …")
        Task {
            let result = await Task.detached { Result { try RemoteEdit(remote: item.url, folder: folder) } }.value
            endActivity(activity)
            switch result {
            case .success(let edit):
                remoteEdits[item.url] = edit
                watchRemoteEdits()
                openInEditor(edit.local)
            case .failure(let error):
                showError("Cannot download \(item.url.displayPath):\n\(error.localizedDescription)")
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
                for panel in [left, right] where panel.directory == edit.remote.parentDirectory { panel.reload() }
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
        if refusesChange(in: active) { return }
        isMultiRenaming = true
        let activity = beginActivity("Listing \(directory.displayPath) …")
        Task {
            // The panel may hide files or be out of date; the preview checks against the folder itself.
            let listing = await Task.detached { Result { try MultiRename.existingNames(in: directory) } }.value
            endActivity(activity)
            switch listing {
            case .success(let existing):
                if let renames = MultiRenameDialog.run(items: items, existing: existing), !renames.isEmpty {
                    return multiRename(renames, in: directory, undoing: false) // still marked as under way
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
        multiRename(last.renames.map { Rename(from: $0.to, to: $0.from) }, in: last.directory, undoing: true)
    }

    private func multiRename(_ renames: [Rename], in directory: URL, undoing: Bool) {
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
                left.clearVisibleMarks()
                right.clearVisibleMarks()
                active.reload(focus: active.directory == directory ? renames.first?.to : nil)
                inactive.reload()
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

/// The one place where menu items are disabled or checked; every feature adds its case here.
extension MainWindowController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(clearFilter(_:)):
            // Clear Filter needs a filter (or its field, while one is being typed).
            return !active.filterField.isHidden
        case #selector(chooseTerminalApp(_:)):
            return validateTerminalApp(menuItem)
        case #selector(multiRename(_:)):
            return !isMultiRenaming && !active.selectedSources.isEmpty
        case #selector(undoMultiRename(_:)):
            return !isMultiRenaming && lastMultiRename != nil
        case #selector(pauseOrResumeTransfer(_:)):
            let resumes = transfers.pausable == nil && transfers.resumable != nil
            menuItem.title = resumes ? "Resume Transfer" : "Pause Transfer"
            return resumes || transfers.pausable != nil
        case #selector(cancelTransfer(_:)):
            // ⌘. goes to the comparison and the size calculations first, and the item says so.
            menuItem.title = comparison != nil ? "Stop Comparing Folders"
                : isCalculatingFolderSizes ? "Stop Folder Sizes" : "Cancel Transfer"
            return comparison != nil || isCalculatingFolderSizes || !transfers.jobs.isEmpty || !commandBar.running.isEmpty
        case #selector(calculateFolderSizes(_:)):
            return !visibleFolders.isEmpty
        case #selector(compareFolders(_:)), #selector(synchronizeFolders(_:)):
            return canCompareFolders
        case #selector(packFiles(_:)):
            return !active.selectedSources.isEmpty
        default:
            return true
        }
    }
}
