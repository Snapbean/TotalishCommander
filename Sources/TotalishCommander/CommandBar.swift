import AppKit
import TotalishCore

/// The one-line command bar above the function keys: Return runs the line, Escape goes back to the panel.
final class CommandBar: NSTextField, NSTextFieldDelegate {
    /// Called with the trimmed line (possibly empty) on Return, and with nil on Escape.
    var onCommit: ((String?) -> Void)?
    /// The commands still running, newest last. ⌘. cancels the newest; quitting the app cancels them all.
    var running: [TransferProgress] = []
    /// The history that ↑ starts to walk through.
    var history: () -> CommandHistory = { CommandHistory() }
    /// The walk through the history with ↑ / ↓; nil until ↑ is pressed and again once a line is run.
    private var recall: CommandRecall?

    init() {
        super.init(frame: .zero)
        font = Theme.font
        placeholderString = "Run a command in the active panel's folder (⇧F9)"
        focusRingType = .none
        delegate = self
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.running.forEach { $0.cancel() } }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            let line = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            stringValue = ""
            recall = nil
            onCommit?(line)
        case #selector(NSResponder.moveUp(_:)):
            if recall?.isBrowsing != true { recall = CommandRecall(history(), draft: stringValue) }
            show(recall?.older(), in: textView)
        case #selector(NSResponder.moveDown(_:)):
            show(recall?.newer(), in: textView)
        case #selector(NSResponder.cancelOperation(_:)):
            recall = nil
            onCommit?(nil)
        default:
            return false
        }
        return true
    }

    /// Leaving the field in any way ends the walk: the next ↑ starts from the line as it is then.
    func controlTextDidEndEditing(_ obj: Notification) {
        recall = nil
    }

    /// Puts a recalled line into the field, the insertion point at its end. Nil (nothing older or newer) changes nothing.
    /// The line replaces the old one like typed text, so ⌘Z takes it back.
    private func show(_ line: String?, in textView: NSTextView) {
        guard let line else { return }
        textView.insertText(line, replacementRange: NSRange(location: 0, length: (textView.string as NSString).length))
    }
}

// MARK: - Terminal and command bar (F9 / ⇧F9)

extension MainWindowController {
    /// Bundle identifier of the chosen terminal app.
    private static let terminalKey = "terminalApp"

    private func isInstalled(_ app: TerminalApp) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleIdentifier) != nil
    }

    /// The chosen terminal app; Terminal when nothing was chosen or the choice has been uninstalled.
    private var terminalApp: TerminalApp {
        let chosen = UserDefaults.standard.string(forKey: Self.terminalKey)
        return Terminal.apps.first { $0.bundleIdentifier == chosen && isInstalled($0) } ?? Terminal.apps[0]
    }

    @objc func chooseTerminalApp(_ sender: NSMenuItem) {
        UserDefaults.standard.set(sender.representedObject as? String, forKey: Self.terminalKey)
    }

    /// A Terminal App item: checked when it is the chosen one, enabled when the app is installed.
    func validateTerminalApp(_ menuItem: NSMenuItem) -> Bool {
        guard let app = Terminal.apps.first(where: { $0.bundleIdentifier == menuItem.representedObject as? String }) else {
            return false
        }
        menuItem.state = app.bundleIdentifier == terminalApp.bundleIdentifier ? .on : .off
        return isInstalled(app)
    }

    /// F9: a terminal window in the active panel's folder. A local folder is opened with the terminal app;
    /// for a remote one the app runs a script that logs in over ssh and changes to the folder.
    @objc func openTerminal(_ sender: Any?) {
        let directory = active.directory.diskFolder, terminal = terminalApp
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: terminal.bundleIdentifier) else {
            return showError("\(terminal.name) is not installed.")
        }
        do {
            let target = try Terminal.target(for: directory, with: terminal)
            NSWorkspace.shared.open([target], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                guard let error else { return }
                Task { @MainActor in
                    self.showError("Cannot open \(terminal.name) in \(directory.displayPath):\n\(error.localizedDescription)")
                }
            }
        } catch {
            showError("Cannot open \(terminal.name) in \(directory.displayPath):\n\(error.localizedDescription)")
        }
    }

    /// ⇧F9: type a command.
    @objc func focusCommandBar(_ sender: Any?) {
        window?.makeFirstResponder(commandBar)
    }

    /// Runs a line from the command bar in the active panel's folder (remote: over ssh), then refreshes
    /// the panels and shows what the command printed, if anything.
    func runCommand(_ command: String?) {
        window?.makeFirstResponder(active.table)
        guard let command, !command.isEmpty else { return }
        if var history = loadCommandHistory() {
            history.add(command)
            save(history)
        }
        let directory = active.directory.diskFolder // inside an archive: the folder the archive is in
        let activity = beginActivity("Running \(command) in \(directory.displayPath) … (⌘. cancels)")
        let progress = TransferProgress()
        commandBar.running.append(progress)
        Task {
            let result = await Task.detached { Result { try Shell.run(command, in: directory, progress: progress) } }.value
            commandBar.running.removeAll { $0 === progress }
            endActivity(activity)
            refresh(nil)
            if progress.isCancelled { return }
            switch result {
            case .success(let finished):
                if finished.status != 0 || !finished.output.isEmpty { showOutput(finished, of: command) }
            case .failure(let error):
                showError("Cannot run \(command) in \(directory.displayPath):\n\(error.localizedDescription)")
            }
        }
    }

    /// The file may be edited by hand, so it is re-read before every use and written back after every change.
    /// Nil when the file is there but cannot be read (no permission, not UTF-8): it must not be overwritten then.
    func loadCommandHistory() -> CommandHistory? {
        guard FileManager.default.fileExists(atPath: commandHistoryFile.path) else { return CommandHistory() }
        return (try? String(contentsOf: commandHistoryFile, encoding: .utf8)).map(CommandHistory.init(text:))
    }

    private func save(_ history: CommandHistory) {
        do {
            try FileManager.default.createDirectory(at: commandHistoryFile.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try history.text.write(to: commandHistoryFile, atomically: true, encoding: .utf8)
        } catch {
            NSLog("Cannot save the command history: \(error.localizedDescription)")
        }
    }

    @objc func editCommandHistory(_ sender: Any?) {
        if let history = loadCommandHistory() { save(history) } // make sure the file exists before opening it
        openInEditor(commandHistoryFile)
    }

    /// ⌘. when no transfer is running: terminates the most recently started command.
    func cancelCommand() -> Bool {
        guard let newest = commandBar.running.last else { return false }
        newest.cancel()
        return true
    }

    private func showOutput(_ result: ShellOutput, of command: String) {
        let alert = NSAlert()
        alert.messageText = command
        if result.status != 0 {
            alert.alertStyle = .warning
            alert.informativeText = "Failed with exit status \(result.status)."
        }
        if !result.output.isEmpty {
            let scroll = NSTextView.scrollableTextView()
            scroll.frame = NSRect(x: 0, y: 0, width: 640, height: 280)
            scroll.borderType = .lineBorder
            let text = scroll.documentView as! NSTextView
            text.isEditable = false
            text.font = Theme.font
            text.string = result.output
            alert.accessoryView = scroll
        }
        alert.runModal()
    }
}
