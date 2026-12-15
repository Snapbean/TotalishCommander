import AppKit
import TotalishCore

/// Full Disk Access can't be requested: the user switches it on in System Settings. These dialogs explain it
/// and open the right page there.
@MainActor
enum FullDiskAccess {
    private static let dontAskKey = "fullDiskAccessDontAsk"
    private static let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    private static let explanation = """
        Without it, macOS asks once for each of Desktop, Documents, Downloads, iCloud Drive, network volumes \
        and removable drives, and folders such as ~/Library/Mail can't be opened at all.

        In System Settings, switch on TotalishCommander under Privacy & Security → Full Disk Access. \
        macOS then offers to quit and reopen the app. You can switch it off there at any time.
        """

    /// Not granted for sure: an unknown answer counts as granted, so nobody is asked for nothing.
    static var isMissing: Bool { PrivacyAccess.hasFullDiskAccess() == false }

    static func openSettings() { NSWorkspace.shared.open(settings) }

    /// At launch, before the panels list anything: asks over `window` unless access is there or the user
    /// said not to ask again, then calls `done`. After "Open System Settings", `done` waits until the user
    /// comes back, so no folder prompt shows up meanwhile.
    static func askAtLaunch(over window: NSWindow, then done: @escaping @MainActor () -> Void) {
        guard !UserDefaults.standard.bool(forKey: dontAskKey), isMissing else { return done() }
        let alert = NSAlert()
        alert.messageText = "Give TotalishCommander Full Disk Access?"
        alert.informativeText = explanation
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Not Now")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"
        alert.beginSheetModal(for: window) { response in
            if alert.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: dontAskKey) }
            guard response == .alertFirstButtonReturn else { return done() }
            openSettings()
            whenActiveAgain(done)
        }
    }

    private static var activeObserver: NSObjectProtocol?

    /// Calls `action` once the app is active again, after the user leaves System Settings.
    private static func whenActiveAgain(_ action: @escaping @MainActor () -> Void) {
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
                activeObserver = nil
                action()
            }
        }
    }

    /// The menu item: the same explanation, or that access is already there.
    static func showStatus() {
        let alert = NSAlert()
        let missing = isMissing
        if missing {
            alert.messageText = "TotalishCommander doesn't have Full Disk Access."
            alert.informativeText = explanation
            alert.addButton(withTitle: "Open System Settings")
            alert.addButton(withTitle: "Cancel")
        } else {
            alert.messageText = "TotalishCommander has Full Disk Access."
            alert.informativeText = "You can switch it off in System Settings under Privacy & Security → Full Disk Access."
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Open System Settings")
        }
        let open: NSApplication.ModalResponse = missing ?.alertFirstButtonReturn : .alertSecondButtonReturn
        if alert.runModal() == open { openSettings() }
    }

    /// A folder macOS refused to list for privacy protection.
    static func showDenied(_ folder: URL) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "macOS doesn't let TotalishCommander open \(folder.path)."
        alert.informativeText = """
            Allow it in System Settings under Privacy & Security → Files & Folders, or give TotalishCommander \
            Full Disk Access there to open every folder without asking.
            """
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "OK")
        if alert.runModal() == .alertFirstButtonReturn { openSettings() }
    }
}
