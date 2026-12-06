import Foundation
import Testing
@testable import TotalishCore

// MARK: - Per-file conflict handling

private func setModified(_ url: URL, _ date: Date) throws {
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
}

@Test func perFileChoicesOverrideThePolicy() throws {
    let s = try Sandbox()
    let special = "sp ace 'q' & co.txt"
    let sources = [try s.file("left/a.txt", "new a"), try s.file("left/b.txt", "new b"),
                   try s.file("left/\(special)", "new s"), try s.file("left/d.txt", "new d"),
                   try s.dir("left/sub")]
    try s.file("left/sub/x.tar.gz", "new x")
    for name in ["a.txt", "b.txt", special, "d.txt", "sub/x.tar.gz"] { try s.file("right/\(name)", "old") }
    let plan = try Transfers.plan(sources: sources, destination: s.root.appendingPathComponent("right"))
    let conflicts = try Transfers.conflicts(in: plan)
    #expect(conflicts.map(\.target.lastPathComponent).sorted() == ["a.txt", "b.txt", "d.txt", special, "x.tar.gz"].sorted())
    #expect(conflicts.allSatisfy { $0.existing.size == 3 && $0.existing.modified != nil && $0.source.modified != nil })

    // d.txt gets no choice, as if it had turned up after the questions: it is left alone, and reported.
    let policies: [String: ConflictPolicy] = ["a.txt": .overwrite, "b.txt": .skip, special: .rename, "x.tar.gz": .rename]
    var choices: [URL: ConflictChoice] = [:]
    for conflict in conflicts {
        guard let policy = policies[conflict.target.lastPathComponent] else { continue }
        choices[conflict.target] = ConflictChoice(policy: policy, existing: conflict.existing)
    }
    let progress = TransferProgress()
    let errors = Transfers.transfer(.copy, plan: plan, policy: .overwrite, choices: choices, progress: progress)
    #expect(errors.map(\.source.lastPathComponent) == ["d.txt"], "\(errors)")
    #expect(errors.first?.message.hasSuffix("right/d.txt already exists, skipped.") == true)
    #expect(s.read("right/a.txt") == "new a")
    #expect(s.read("right/b.txt") == "old")
    #expect(s.read("right/d.txt") == "old")
    #expect(s.read("right/\(special)") == "old" && s.read("right/sp ace 'q' & co (2).txt") == "new s")
    #expect(s.read("right/sub/x.tar.gz") == "old" && s.read("right/sub/x.tar (2).gz") == "new x")
    #expect(progress.snapshot.doneBytes == progress.snapshot.totalBytes)

    // Keeping both again takes the next free number; a move leaves no source behind.
    let again = Transfers.transfer(.move, plan: [(sources[2], s.root.appendingPathComponent("right/\(special)"))],
                                   policy: .rename)
    #expect(again.isEmpty, "\(again)")
    #expect(s.read("right/sp ace 'q' & co (3).txt") == "new s" && !s.exists("left/\(special)"))
}

@Test func overwriteAppliesOnlyToTheFileThatWasSeen() throws {
    let s = try Sandbox()
    let a = try s.file("left/a.txt", "new a"), b = try s.file("left/b.txt", "new b")
    try s.file("right/a.txt", "old"); try s.file("right/b.txt", "old")
    let plan = try Transfers.plan(sources: [a, b], destination: s.root.appendingPathComponent("right"))
    let choices = try #require(Transfers.resolve(try Transfers.conflicts(in: plan)) { _, _ in (.overwrite, true) })
    #expect(choices.count == 2)

    // Something else (an earlier job in the queue, another app) replaces a.txt after the answer.
    try s.file("right/a.txt", "someone else's")
    let errors = Transfers.transfer(.copy, plan: plan, policy: .skip, choices: choices)
    #expect(errors.map(\.source.lastPathComponent) == ["a.txt"], "\(errors)")
    #expect(errors.first?.message.contains("changed after you chose to overwrite it") == true)
    #expect(s.read("right/a.txt") == "someone else's" && s.read("right/b.txt") == "new b")

    // "Overwrite if Newer" is an answer about the file that was shown, too.
    let newer = try #require(Transfers.resolve(try Transfers.conflicts(in: plan)) { _, _ in (.overwriteIfNewer, true) })
    try setModified(a, Date().addingTimeInterval(3600)); try setModified(b, Date().addingTimeInterval(3600))
    try s.file("right/b.txt", "replaced since")
    let later = Transfers.transfer(.copy, plan: plan, policy: .skip, choices: newer)
    #expect(later.map(\.source.lastPathComponent) == ["b.txt"], "\(later)")
    #expect(s.read("right/a.txt") == "new a" && s.read("right/b.txt") == "replaced since")

    // With no existing files and empty choices nothing is reported.
    #expect(Transfers.transfer(.copy, plan: try Transfers.plan(sources: [a], destination: try s.dir("empty")),
                               policy: .skip, choices: [:]).isEmpty)
}

@Test func overwriteIfNewerComparesModificationDates() throws {
    let s = try Sandbox()
    let newer = try s.file("left/newer.txt", "new"), older = try s.file("left/older.txt", "new")
    let same = try s.file("left/same.txt", "new")
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    try setModified(newer, now); try setModified(older, now.addingTimeInterval(-60)); try setModified(same, now)
    for name in ["newer.txt", "older.txt", "same.txt"] {
        try setModified(try s.file("right/\(name)", "old"), now.addingTimeInterval(name == "newer.txt" ? -1 : 0))
    }
    let plan = try Transfers.plan(sources: [newer, older, same], destination: s.root.appendingPathComponent("right"))
    #expect(Transfers.transfer(.copy, plan: plan, policy: .overwriteIfNewer).isEmpty)
    #expect(s.read("right/newer.txt") == "new" && s.read("right/older.txt") == "old" && s.read("right/same.txt") == "old")
}

@Test func newerIgnoresWhatRemoteListingsCannotShow() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let minute = Calendar.current.dateInterval(of: .minute, for: now)!.start
    func item(_ url: URL, _ modified: Date?, dateOnly: Bool = false) -> FileItem {
        FileItem(url: url, name: "f", isDirectory: false, isHidden: false, size: 1, modified: modified, isDateOnly: dateOnly)
    }
    let local = URL(fileURLWithPath: "/x/f"), remote = URL.remote(host: "h", path: "/x/f")

    #expect(Transfers.isNewer(item(local, minute.addingTimeInterval(31)), than: item(local, minute.addingTimeInterval(30))))
    #expect(!Transfers.isNewer(item(local, minute), than: item(local, minute)))
    #expect(!Transfers.isNewer(item(local, nil), than: item(local, minute)))
    #expect(!Transfers.isNewer(item(local, minute), than: item(remote, nil)))
    // The upload of a file saved at :30 is listed at :00; the file is not newer than its own copy.
    #expect(!Transfers.isNewer(item(local, minute.addingTimeInterval(30)), than: item(remote, minute)))
    #expect(Transfers.isNewer(item(local, minute.addingTimeInterval(60)), than: item(remote, minute)))
    #expect(Transfers.isNewer(item(remote, minute.addingTimeInterval(60)), than: item(local, minute.addingTimeInterval(59))))
    // A listing without a time is compared by the day.
    let day = Calendar.current.startOfDay(for: now)
    #expect(!Transfers.isNewer(item(local, day.addingTimeInterval(3600)), than: item(remote, day, dateOnly: true)))
    #expect(Transfers.isNewer(item(local, day.addingTimeInterval(86_400)), than: item(remote, day, dateOnly: true)))
    #expect(Transfers.isNewer(item(remote, day, dateOnly: true), than: item(local, day.addingTimeInterval(-1))))
}

/// sftp lists a file dated after this Mac's clock (the server's clock is ahead) without its time, like an
/// old file. Such a file, changed at 15:00, must not lose to a local one from 10:00 the same day.
@Test func futureDatedListingIsNotOlderThanALocalFileOfTheSameDay() throws {
    let now = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 14, minute: 59)))
    let dir = URL.remote(host: "h", path: "/data")
    let listed = SFTPListing.parse("""
        -rw-r--r--    ? 1000     1000           10 Dec  6  2026 /data/ahead.txt
        -rw-r--r--    ? 1000     1000           10 Dec  6 09:00 /data/morning.txt
        """, in: dir, now: now)
    #expect(listed.map(\.isDateOnly) == [true, false])
    let ten = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 10)))
    let local = FileItem(url: URL(fileURLWithPath: "/x/ahead.txt"), name: "ahead.txt", isDirectory: false,
                         isHidden: false, size: 10, modified: ten)
    #expect(!Transfers.isNewer(local, than: listed[0]))
    #expect(Transfers.isNewer(local, than: listed[1]))
}

@Test func onlyRemoteFilesOldEnoughToShowAChangeAreResumed() {
    let listed = Date(timeIntervalSince1970: 1_700_000_000)
    func item(_ url: URL, _ modified: Date?, dateOnly: Bool = false) -> FileItem {
        FileItem(url: url, name: "f", isDirectory: false, isHidden: false, size: 1, modified: modified, isDateOnly: dateOnly)
    }
    let local = URL(fileURLWithPath: "/x/f"), remote = URL.remote(host: "h", path: "/x/f")
    let today = Calendar.current.startOfDay(for: listed)

    #expect(Transfers.changesShow(in: item(local, listed), listed: listed)) // local dates are exact
    #expect(Transfers.changesShow(in: item(remote, listed.addingTimeInterval(-121)), listed: listed))
    #expect(!Transfers.changesShow(in: item(remote, listed.addingTimeInterval(-119)), listed: listed))
    #expect(!Transfers.changesShow(in: item(remote, listed.addingTimeInterval(600)), listed: listed)) // server clock ahead
    #expect(!Transfers.changesShow(in: item(remote, nil), listed: listed))
    #expect(Transfers.changesShow(in: item(remote, today.addingTimeInterval(-86_400), dateOnly: true), listed: listed))
    #expect(!Transfers.changesShow(in: item(remote, today, dateOnly: true), listed: listed))
    #expect(!Transfers.changesShow(in: item(remote, today.addingTimeInterval(86_400), dateOnly: true), listed: listed))
}

@Test func freeNamesKeepTheExtension() {
    #expect(Transfers.freeName(for: "a.txt", isDirectory: false, taken: ["a.txt"]) == "a (2).txt")
    #expect(Transfers.freeName(for: "a.txt", isDirectory: false, taken: ["a.txt", "A (2).TXT", "a (3).txt"]) == "a (4).txt")
    #expect(Transfers.freeName(for: "archive.tar.gz", isDirectory: false, taken: []) == "archive.tar (2).gz")
    #expect(Transfers.freeName(for: ".zshrc", isDirectory: false, taken: []) == ".zshrc (2)")
    #expect(Transfers.freeName(for: "README", isDirectory: false, taken: []) == "README (2)")
    #expect(Transfers.freeName(for: "My.Folder", isDirectory: true, taken: []) == "My.Folder (2)")
    #expect(Transfers.freeName(for: "sp ace 'q' & co.txt", isDirectory: false, taken: []) == "sp ace 'q' & co (2).txt")
}

@Test func resolvingConflictsAsksPerFileUntilApplyToAll() {
    func conflict(_ name: String) -> Conflict {
        let item = FileItem(url: URL(fileURLWithPath: "/src/\(name)"), name: name, isDirectory: false, isHidden: false,
                            size: 1, modified: nil)
        return Conflict(source: item, existing: item, target: .remote(host: "h", path: "/dst/\(name)"))
    }
    let conflicts = ["a", "b c", "d", "e"].map(conflict)
    var asked: [String] = []

    // Nothing to ask about.
    #expect(Transfers.resolve([]) { _, _ in asked.append("?"); return nil } == [:])
    #expect(asked.isEmpty)

    let choices = Transfers.resolve(conflicts) { conflict, remaining in
        asked.append("\(conflict.target.lastPathComponent):\(remaining)")
        return conflict.target.lastPathComponent == "a" ? (.overwrite, false) : (.rename, true)
    }
    #expect(asked == ["a:3", "b c:2"])
    #expect(choices?.mapValues(\.policy) == [conflicts[0].target: .overwrite, conflicts[1].target: .rename,
                                             conflicts[2].target: .rename, conflicts[3].target: .rename])
    #expect(choices?[conflicts[2].target]?.existing == conflicts[2].existing)

    // Cancel at any file cancels everything.
    #expect(Transfers.resolve(conflicts) { conflict, _ in conflict.target.lastPathComponent == "d" ? nil : (.skip, false) } == nil)
}

// MARK: - Pausing

@Test func pausedTransferWaitsUntilResumed() throws {
    let s = try Sandbox()
    try s.file("src/a.txt", "A"); try s.file("src/b c.txt", "B")
    let plan = try Transfers.plan(sources: [s.root.appendingPathComponent("src")], destination: try s.dir("dst"))
    let progress = TransferProgress()
    progress.pause()
    #expect(progress.snapshot.isPaused)
    let finished = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var errors: [TransferError] = []
    DispatchQueue.global().async {
        errors = Transfers.transfer(.copy, plan: plan, policy: .skip, progress: progress)
        finished.signal()
    }
    #expect(finished.wait(timeout: .now() + 0.3) == .timedOut)
    #expect(!s.exists("dst/src"))
    progress.resume()
    #expect(finished.wait(timeout: .now() + 10) == .success)
    #expect(errors.isEmpty && s.read("dst/src/a.txt") == "A" && s.read("dst/src/b c.txt") == "B")
    #expect(!progress.snapshot.isPaused)
}

@Test func cancelEndsAPausedTransfer() throws {
    let s = try Sandbox()
    try s.file("src/a.txt", "A")
    let plan = try Transfers.plan(sources: [s.root.appendingPathComponent("src")], destination: try s.dir("dst"))
    let progress = TransferProgress()
    progress.pause()
    let finished = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        Transfers.transfer(.copy, plan: plan, policy: .skip, progress: progress)
        finished.signal()
    }
    #expect(finished.wait(timeout: .now() + 0.3) == .timedOut)
    progress.cancel()
    #expect(finished.wait(timeout: .now() + 10) == .success)
    #expect(!s.exists("dst/src"))
}

// MARK: - Queue

/// What the jobs of a test did, in order.
private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var entries: [String] { lock.withLock { lines } }
}

@MainActor private func eventually(_ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(10)
    while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(condition())
}

@MainActor @Test func queueRunsJobsOneAtATimeInOrder() async {
    let queue = TransferQueue()
    let log = Log(), gate = DispatchSemaphore(value: 0)
    var completed: [String] = []
    let failure = TransferError(source: URL(fileURLWithPath: "/x"), message: "failed")
    let a = queue.add({ _ in log.add("a"); gate.wait(); return [] }) { completed.append("a:\($0.count)") }
    let b = queue.add({ _ in log.add("b"); return [failure] }) { completed.append("b:\($0.count)") }
    let c = queue.add({ _ in log.add("c"); return [] }) { completed.append("c:\($0.count)") }
    #expect(a.state == .running && b.state == .queued && c.state == .queued)
    await eventually { log.entries == ["a"] }
    try? await Task.sleep(for: .milliseconds(50))
    #expect(log.entries == ["a"] && queue.jobs.count == 3) // b waits for a
    gate.signal()
    await eventually { queue.jobs.isEmpty && completed.count == 3 }
    #expect(log.entries == ["a", "b", "c"])
    #expect(completed == ["a:0", "b:1", "c:0"])
}

@MainActor @Test func pausingLetsTheNextJobRunAndResumingWaitsForItsTurn() async {
    let queue = TransferQueue()
    let log = Log(), gateA = DispatchSemaphore(value: 0), gateB = DispatchSemaphore(value: 0)
    let a = queue.add({ progress in
        log.add("a")
        gateA.wait()
        log.add((try? progress.waitWhilePaused()) == nil ? "a cancelled" : "a continued")
        return []
    }) { _ in }
    let b = queue.add({ _ in log.add("b"); gateB.wait(); return [] }) { _ in }
    await eventually { log.entries == ["a"] }

    queue.pause(a)
    #expect(a.state == .paused && a.progress.isPaused && b.state == .running)
    gateA.signal() // a reaches its next file and waits there
    await eventually { log.entries == ["a", "b"] }

    queue.resume(a) // b still runs: a queues up behind it and stays held
    #expect(a.state == .queued && a.progress.isPaused && b.state == .running)
    try? await Task.sleep(for: .milliseconds(50))
    #expect(log.entries == ["a", "b"])

    gateB.signal()
    await eventually { queue.jobs.isEmpty }
    #expect(log.entries == ["a", "b", "a continued"])
}

@MainActor @Test func pausedQueuedJobIsSkippedUntilResumed() async {
    let queue = TransferQueue()
    let log = Log(), gate = DispatchSemaphore(value: 0)
    queue.add({ _ in log.add("a"); gate.wait(); return [] }) { _ in }
    let b = queue.add({ _ in log.add("b"); return [] }) { _ in }
    let c = queue.add({ _ in log.add("c"); return [] }) { _ in }
    queue.pause(b)
    #expect(b.state == .paused && c.state == .queued)
    gate.signal()
    await eventually { queue.jobs.count == 1 }
    #expect(log.entries == ["a", "c"] && b.state == .paused)
    queue.resume(b)
    await eventually { queue.jobs.isEmpty }
    #expect(log.entries == ["a", "c", "b"])
}

@MainActor @Test func cancelRemovesQueuedJobsAndStopsTheNewestFirst() async {
    let queue = TransferQueue()
    let log = Log(), gate = DispatchSemaphore(value: 0)
    var completed: [String] = []
    let a = queue.add({ progress in
        log.add("a")
        gate.wait()
        return progress.isCancelled ? [] : [TransferError(source: URL(fileURLWithPath: "/x"), message: "not cancelled")]
    }) { completed.append("a:\($0.count)") }
    let b = queue.add({ _ in log.add("b"); return [] }) { completed.append("b:\($0.count)") }
    let c = queue.add({ _ in log.add("c"); return [] }) { completed.append("c:\($0.count)") }
    await eventually { log.entries == ["a"] }

    queue.cancel(b) // never started: gone at once
    #expect(queue.jobs.count == 2 && completed == ["b:0"])
    #expect(!b.started && a.started)
    #expect(queue.cancelNewest()) // c
    #expect(queue.jobs.count == 1 && queue.jobs[0] === a && completed == ["b:0", "c:0"])
    #expect(c.progress.isCancelled && !a.progress.isCancelled)
    #expect(queue.cancelNewest()) // a runs: it is told to stop and leaves when its work returns
    #expect(a.progress.isCancelled && queue.jobs.count == 1)
    #expect(!queue.cancelNewest()) // nothing left to cancel
    gate.signal()
    await eventually { queue.jobs.isEmpty }
    #expect(log.entries == ["a"] && completed == ["b:0", "c:0", "a:0"])
    #expect(!TransferQueue().cancelNewest())
}

@MainActor @Test func pauseAndResumeCommandsPickTheirJob() async {
    let queue = TransferQueue()
    let gate = DispatchSemaphore(value: 0)
    #expect(queue.pausable == nil && queue.resumable == nil)
    let a = queue.add({ progress in gate.wait(); try? progress.waitWhilePaused(); return [] }) { _ in }
    let b = queue.add({ _ in gate.wait(); return [] }) { _ in }
    #expect(queue.pausable === a && queue.resumable == nil)

    // A lost connection holds the job, which keeps its turn.
    a.progress.interrupt("connection lost")
    #expect(a.isInterrupted && queue.pausable == nil && queue.resumable === a && b.state == .queued)
    queue.resume(a)
    #expect(!a.isInterrupted && a.state == .running && queue.pausable === a)

    queue.pause(a)
    #expect(queue.pausable === b && queue.resumable === a)
    queue.cancel(a)
    #expect(queue.resumable == nil)
    gate.signal(); gate.signal()
    await eventually { queue.jobs.isEmpty }
}
