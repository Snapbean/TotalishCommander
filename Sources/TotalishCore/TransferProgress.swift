import Foundation

/// Thread-safe byte progress of a copy/move. The engine writes to it from a background thread;
/// the UI reads `snapshot` on a timer.
public final class TransferProgress: @unchecked Sendable {
    public struct Snapshot: Sendable {
        public let totalBytes: Int64
        public let doneBytes: Int64
        public let currentName: String
        public let isPaused: Bool
        /// Why the engine stopped by itself (a lost connection) and waits to be resumed; nil otherwise.
        public let interruption: String?

        public var fraction: Double {
            totalBytes > 0 ? min(1, Double(doneBytes) / Double(totalBytes)) : 0
        }
    }

    private let lock = NSCondition()
    private var total: Int64 = 0
    private var finished: Int64 = 0
    private var currentBytes: Int64 = 0
    private var currentSize: Int64 = 0
    private var currentName = ""
    private var currentTarget: URL?
    private var cancelled = false
    private var paused = false
    private var interruption: String?
    private var interruptHandler: (() -> Void)?
    private var interrupts = 0

    public init() {}

    // MARK: - Cancellation

    public var isCancelled: Bool { lock.withLock { cancelled } }

    /// Stops the transfer: the engine finishes no further files and interrupts the running one.
    public func cancel() {
        let handler = lock.withLock { () -> (() -> Void)? in
            cancelled = true
            lock.broadcast()
            return takeHandler()
        }
        handler?()
    }

    /// How to interrupt the work in flight (e.g. terminate an sftp process), for a cancel or a pause.
    /// Runs at once if already cancelled or paused.
    func onInterrupt(_ handler: (() -> Void)?) {
        let runNow = lock.withLock { () -> (() -> Void)? in
            interruptHandler = handler
            return cancelled || paused ? takeHandler() : nil
        }
        runNow?()
    }

    /// How often work in flight was interrupted. Work that ran across a change of this number may be
    /// incomplete whatever it reported.
    var interruptCount: Int { lock.withLock { interrupts } }

    /// Call with the lock held.
    private func takeHandler() -> (() -> Void)? {
        if interruptHandler != nil { interrupts += 1 }
        return interruptHandler
    }

    func checkCancelled() throws {
        if isCancelled { throw TransferCancelled() }
    }

    // MARK: - Pausing

    public var isPaused: Bool { lock.withLock { paused } }

    /// Holds the transfer: the running file is interrupted and continues from where it stopped after `resume()`.
    public func pause() {
        let handler = lock.withLock { () -> (() -> Void)? in
            paused = true
            return takeHandler()
        }
        handler?()
    }

    public func resume() {
        lock.withLock {
            paused = false
            interruption = nil
            lock.broadcast()
        }
    }

    /// The engine pauses by itself, e.g. after losing the connection: nothing is lost, `resume()` continues.
    func interrupt(_ reason: String) {
        lock.withLock {
            paused = true
            interruption = reason
        }
    }

    /// Blocks while paused; throws once cancelled. The engine calls it before every file.
    func waitWhilePaused() throws {
        let stop = lock.withLock { () -> Bool in
            while paused && !cancelled { lock.wait() }
            return cancelled
        }
        if stop { throw TransferCancelled() }
    }

    public var snapshot: Snapshot {
        lock.withLock {
            Snapshot(totalBytes: total, doneBytes: finished + min(currentBytes, currentSize), currentName: currentName,
                     isPaused: paused, interruption: interruption)
        }
    }

    func addTotal(_ bytes: Int64) {
        lock.withLock { total += bytes }
    }

    /// A file starts copying to `target`.
    func begin(_ name: String, target: URL, size: Int64) {
        lock.withLock {
            currentName = name
            currentTarget = target
            currentSize = size
            currentBytes = 0
        }
    }

    /// The file passed to the last `begin` is complete.
    func finish() {
        lock.withLock {
            finished += currentSize
            currentSize = 0
            currentBytes = 0
            currentTarget = nil
        }
    }

    /// Bytes that needn't be copied after all (skipped existing files, instant renames).
    func skip(_ bytes: Int64) {
        lock.withLock { finished += bytes }
    }

    /// The file being copied right now, for polling its partial size.
    func currentFile() -> (target: URL, size: Int64)? {
        lock.withLock { currentTarget.map { ($0, currentSize) } }
    }

    /// Partial size of `target`, ignored if another file has started since it was measured.
    func update(_ bytes: Int64, for target: URL) {
        lock.withLock { if currentTarget == target { currentBytes = bytes } }
    }
}

struct TransferCancelled: Error {}

/// Measures how far the current file has got by checking the partially written target.
/// Remote targets cost a round trip, so they're checked less often and only for larger files.
final class ProgressPoller: @unchecked Sendable {
    private let stopSignal = DispatchSemaphore(value: 0)

    init(_ progress: TransferProgress) {
        DispatchQueue.global(qos: .utility).async { [stopSignal] in
            var tick = 0
            while stopSignal.wait(timeout: .now() + 0.5) == .timedOut {
                tick += 1
                guard !progress.isPaused, let (target, size) = progress.currentFile(), size > 1_000_000 else { continue }
                if target.isRemote {
                    guard tick % 2 == 0, let bytes = try? SFTP.size(of: target) else { continue }
                    progress.update(bytes, for: target)
                } else if let bytes = (try? FileManager.default.attributesOfItem(atPath: target.path))?[.size] as? Int64 {
                    progress.update(bytes, for: target)
                }
            }
        }
    }

    func stop() { stopSignal.signal() }
}
