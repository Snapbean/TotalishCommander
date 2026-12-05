import AppKit
import TotalishCore

final class MainWindowController: NSWindowController, NSWindowDelegate, PanelControllerDelegate {
    private let left: PanelController
    private let right: PanelController
    private(set) var active: PanelController
    private var inactive: PanelController { active === left ? right : left }
    private var runningOperations = 0
    private var started = false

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
        window.appearance = NSAppearance(named: .aqua) // fixed retro palette, independent of dark mode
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
        split.spacing = 6

        let bar = FunctionKeyBar(items: [
            ("F3", "View", #selector(toggleQuickLook(_:))),
            ("F4", "Edit", #selector(editFile(_:))),
            ("F5", "Copy", #selector(copyFiles(_:))),
            ("F6", "Move", #selector(moveFiles(_:))),
            ("⇧F6", "Rename", #selector(renameFile(_:))),
            ("F7", "NewFolder", #selector(makeDirectory(_:))),
            ("F8", "Delete", #selector(deleteFiles(_:))),
            ("⌘⇧G", "GoTo", #selector(goToFolder(_:))),
            ("⌘⇧.", "Hidden", #selector(toggleHidden(_:))),
        ])

        let content = NSView()
        for v in [split, bar] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: content.topAnchor, constant: 6),
            split.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 6),
            split.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -6),
            bar.topAnchor.constraint(equalTo: split.bottomAnchor, constant: 6),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 6),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -6),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -6),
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
        UserDefaults.standard.set(panel.directory.path, forKey: panel === left ? Keys.left : Keys.right)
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
        // Pick up changes made by other apps while we were in the background.
        guard started, runningOperations == 0 else { return }
        left.reload()
        right.reload()
    }

    // MARK: - Commands

    @objc func copyFiles(_ sender: Any?) { transfer(.copy) }
    @objc func moveFiles(_ sender: Any?) { transfer(.move) }

    private func transfer(_ kind: TransferKind) {
        let sources = active.selectedSources
        guard !sources.isEmpty else { return NSSound.beep() }
        let verb = kind == .copy ? "Copy" : "Move"
        let what = sources.count == 1 ? "\"\(sources[0].lastPathComponent)\"" : "\(sources.count) items"
        guard let input = Dialogs.prompt(title: "\(verb) \(what) to:", value: inactive.directory.path + "/",
                                         confirm: verb) else { return }
        let destination = resolve(input)
        let plan = FileOperations.plan(sources: sources, destination: destination)

        let conflicts = FileOperations.conflicts(in: plan)
        let policy: ConflictPolicy
        if conflicts.isEmpty {
            policy = .skip
        } else if let chosen = Dialogs.askOverwrite(conflicts) {
            policy = chosen
        } else {
            return
        }
        run("\(verb == "Copy" ? "Copying" : "Moving") \(what)…") {
            FileOperations.transfer(kind, plan: plan, policy: policy)
        }
    }

    /// F4: open the file under the cursor in the default plain-text editor, whatever its type.
    @objc func editFile(_ sender: Any?) {
        guard let item = active.cursorItem, !item.isDirectory else { return NSSound.beep() }
        guard let editor = NSWorkspace.shared.urlForApplication(toOpen: .plainText) else {
            return showError("No default text editor found.")
        }
        NSWorkspace.shared.open([item.url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let error else { return }
            Task { @MainActor in self.showError("Cannot open \(item.name):\n\(error.localizedDescription)") }
        }
    }

    @objc func renameFile(_ sender: Any?) {
        guard let item = active.cursorItem, !item.isParentLink else { return NSSound.beep() }
        let baseLength = (item.isDirectory ? item.name : item.baseName).utf16.count
        guard let newName = Dialogs.prompt(title: "Rename \"\(item.name)\" to:", value: item.name,
                                           selection: NSRange(location: 0, length: baseLength), confirm: "Rename"),
              newName != item.name, !newName.isEmpty else { return }
        let target = resolve(newName)
        let errors = FileOperations.transfer(.move, plan: FileOperations.plan(sources: [item.url], destination: target),
                                             policy: .skip)
        if FileManager.default.fileExists(atPath: target.path) == false || !errors.isEmpty {
            report(errors)
        }
        active.reload(focus: target.deletingLastPathComponent() == active.directory ? target.lastPathComponent : nil)
        inactive.reload()
    }

    @objc func makeDirectory(_ sender: Any?) {
        guard let name = Dialogs.prompt(title: "New folder:", value: "", confirm: "Create"), !name.isEmpty else { return }
        do {
            let url = try FileOperations.makeDirectory(named: name, in: active.directory)
            // For nested paths like "a/b", focus the first component.
            let first = url.pathComponents.dropFirst(active.directory.pathComponents.count).first
            active.reload(focus: first)
            if inactive.directory == active.directory { inactive.reload() }
        } catch {
            showError(error.localizedDescription)
        }
    }

    @objc func deleteFiles(_ sender: Any?) {
        let sources = active.selectedSources
        guard !sources.isEmpty else { return NSSound.beep() }
        let what = sources.count == 1 ? "\"\(sources[0].lastPathComponent)\"" : "\(sources.count) items"
        guard Dialogs.confirm(title: "Move \(what) to the Trash?", confirm: "Move to Trash") else { return }
        run("Moving \(what) to Trash…") { FileOperations.trash(sources) }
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

    @objc func goToFolder(_ sender: Any?) {
        guard let input = Dialogs.prompt(title: "Go to folder:", value: active.directory.path, confirm: "Go"),
              !input.isEmpty else { return }
        var url = resolve(input)
        var focus: String?
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
            focus = url.lastPathComponent // a file path jumps to its folder with the cursor on it
            url = url.deletingLastPathComponent()
        }
        active.navigate(to: url, focus: focus)
    }

    @objc func goHome(_ sender: Any?) {
        active.navigate(to: FileManager.default.homeDirectoryForCurrentUser)
    }

    @objc func syncOtherPanel(_ sender: Any?) {
        inactive.navigate(to: active.directory)
    }

    // MARK: - Helpers

    /// Expands "~" and resolves relative paths against the active panel's directory.
    private func resolve(_ input: String) -> URL {
        let expanded = (input as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return URL(fileURLWithPath: expanded).standardizedFileURL }
        return active.directory.appendingPathComponent(expanded).standardizedFileURL
    }

    /// Runs a file operation off the main thread, then refreshes both panels and reports errors.
    private func run(_ description: String, _ work: @escaping @Sendable () -> [TransferError]) {
        runningOperations += 1
        window?.subtitle = description
        Task {
            let errors = await Task.detached(priority: .userInitiated, operation: work).value
            runningOperations -= 1
            if runningOperations == 0 { window?.subtitle = "" }
            left.clearMarks()
            right.clearMarks()
            left.reload()
            right.reload()
            report(errors)
        }
    }

    private func report(_ errors: [TransferError]) {
        guard !errors.isEmpty else { return }
        let lines = errors.prefix(15).map(\.description)
        let more = errors.count > 15 ? "\n…and \(errors.count - 15) more" : ""
        showError(lines.joined(separator: "\n") + more)
    }
}
