import AppKit
import TotalishCore

// MARK: - Pausing transfers (⌘P)

extension MainWindowController {
    /// ⌘P: pause the running copy/move; when none runs, resume the first paused one.
    @objc func pauseOrResumeTransfer(_ sender: Any?) {
        if let job = transfers.pausable {
            transfers.pause(job)
        } else if let job = transfers.resumable {
            transfers.resume(job)
        } else {
            NSSound.beep()
        }
    }
}
