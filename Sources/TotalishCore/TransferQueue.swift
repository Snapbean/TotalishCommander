import Foundation

/// Copy/move jobs that run one at a time, in the order they were added.
/// Pausing the running job lets the next one start; a resumed job continues as soon as nothing else runs.
@MainActor
public final class TransferQueue {
    @MainActor
    public final class Job {
        public enum State: Sendable {
            /// Waiting for its turn: not started yet, or resumed while another job runs.
            case queued
            case running
            case paused
        }

        /// What the job reports to, and what pauses and cancels its work.
        public let progress = TransferProgress()
        public fileprivate(set) var state = State.queued
        /// Whether its work has begun. A job cancelled before that changed nothing.
        public fileprivate(set) var started = false
        fileprivate let work: @Sendable (TransferProgress) -> [TransferError]
        fileprivate let completion: ([TransferError]) -> Void

        fileprivate init(work: @escaping @Sendable (TransferProgress) -> [TransferError],
                         completion: @escaping ([TransferError]) -> Void) {
            self.work = work
            self.completion = completion
        }

        /// A lost connection stopped the job; it keeps its turn until it is resumed or cancelled.
        public var isInterrupted: Bool { state == .running && progress.isPaused }
    }

    public private(set) var jobs: [Job] = []

    public init() {}

    /// Queues `work`, which runs off the main thread and must follow the progress it is given.
    /// `completion` is called once, when the job has left the queue: finished or cancelled.
    @discardableResult
    public func add(_ work: @escaping @Sendable (TransferProgress) -> [TransferError],
                    completion: @escaping ([TransferError]) -> Void) -> Job {
        let job = Job(work: work, completion: completion)
        jobs.append(job)
        startNext()
        return job
    }

    public func pause(_ job: Job) {
        job.state = .paused
        job.progress.pause()
        startNext()
    }

    public func resume(_ job: Job) {
        if job.isInterrupted {
            job.progress.resume()
        } else if job.state == .paused {
            job.state = .queued
            startNext()
        }
    }

    public func cancel(_ job: Job) {
        job.progress.cancel()
        // A job that never ran has nothing to unwind; a started one ends through its work.
        guard !job.started, let index = jobs.firstIndex(where: { $0 === job }) else { return }
        jobs.remove(at: index)
        job.completion([])
    }

    /// Cancels the most recently added job. Returns false when there is nothing to cancel.
    public func cancelNewest() -> Bool {
        guard let job = jobs.last(where: { !$0.progress.isCancelled }) else { return false }
        cancel(job)
        return true
    }

    /// The job a "pause" command applies to: the one that is running.
    public var pausable: Job? {
        jobs.first { $0.state == .running && !$0.progress.isPaused && !$0.progress.isCancelled }
    }

    /// The job a "resume" command applies to: the first paused or interrupted one.
    public var resumable: Job? {
        jobs.first { ($0.state == .paused || $0.isInterrupted) && !$0.progress.isCancelled }
    }

    private func startNext() {
        guard !jobs.contains(where: { $0.state == .running }),
              let job = jobs.first(where: { $0.state == .queued }) else { return }
        job.state = .running
        job.progress.resume()
        guard !job.started else { return } // its work was waiting in the pause
        job.started = true
        let work = job.work, progress = job.progress
        Task {
            let errors = await Task.detached(priority: .userInitiated) { work(progress) }.value
            jobs.removeAll { $0 === job }
            startNext()
            job.completion(errors)
        }
    }
}
