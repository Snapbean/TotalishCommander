import AppKit
import TotalishCore

/// The one-line command bar above the function keys: Return runs the line, Escape goes back to the panel.
final class CommandBar: NSTextField, NSTextFieldDelegate {
    /// Called with the trimmed line (possibly empty) on Return, and with nil on Escape.
    var onCommit: ((String?) -> Void)?
    /// The commands still running, newest last. ⌘. cancels the newest; quitting the app cancels them all.
    var running: [TransferProgress] = []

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
            onCommit?(line)
        case #selector(NSResponder.cancelOperation(_:)):
            onCommit?(nil)
        default:
            return false
        }
        return true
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
