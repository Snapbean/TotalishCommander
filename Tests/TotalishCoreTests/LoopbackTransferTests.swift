import Foundation
import Testing
@testable import TotalishCore

/// Pause, resume and cancel with the real sftp client, against a local sftp-server process instead of
/// ssh (`SFTP.loopbackUsers`): "remote" paths are folders of the sandbox. One at a time: the tests
/// move a few hundred megabytes each and depend on catching a transfer mid-file.
@Suite(.serialized) final class LoopbackTransferTests {
    private static let megabyte = 1_048_576
    private static let size = Int64(256 * megabyte)

    // The seam is on for the length of each test; counted, because other loopback suites run alongside.
    init() {
        SFTP.loopbackUsers.withLock { $0 += 1 }
    }

    deinit {
        SFTP.loopbackUsers.withLock { $0 -= 1 }
    }

    private func setModified(_ url: URL, _ date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    private func remote(_ url: URL) -> URL { .remote(host: SFTP.loopbackHost, path: url.path) }

    /// 256 MB in which every megabyte differs, so content at the wrong offset shows.
    private func writeBigFile(_ url: URL, seed: UInt8 = 0) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        var block = Data((0..<Self.megabyte).map { _ in UInt8.random(in: 0...255) })
        let out = try FileHandle(forWritingTo: url)
        for index in 0..<256 {
            block[0] = UInt8(index)
            block[1] = seed
            try out.write(contentsOf: block)
        }
        try out.close()
    }

    private func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64) ?? 0
    }

    private func sameContent(_ a: URL, _ b: URL, after offset: Int = 0) throws -> Bool {
        let x = try Data(contentsOf: a, options: .alwaysMapped), y = try Data(contentsOf: b, options: .alwaysMapped)
        return x.count == y.count && x.dropFirst(offset) == y.dropFirst(offset)
    }

    private func overwrite(_ url: URL, with byte: UInt8) throws {
        let handle = try FileHandle(forUpdating: url)
        try handle.write(contentsOf: Data(repeating: byte, count: 16))
        try handle.close()
    }

    private func head(_ url: URL) throws -> Data? { try FileHandle(forReadingFrom: url).read(upToCount: 16) }

    /// A transfer running in the background.
    private final class Run: @unchecked Sendable {
        let progress = TransferProgress()
        private let finished = DispatchSemaphore(value: 0)
        private(set) var errors: [TransferError] = []

        /// `paused`: the transfer takes its inventory and then waits, before the first file.
        init(_ kind: TransferKind, _ plan: Transfers.Plan, paused: Bool = false) {
            if paused { progress.pause() }
            DispatchQueue.global().async { [self] in
                errors = Transfers.transfer(kind, plan: plan, policy: .skip, progress: progress)
                finished.signal()
            }
        }

        var isFinished: Bool {
            guard finished.wait(timeout: .now()) == .success else { return false }
            finished.signal()
            return true
        }

        func wait() -> [TransferError] {
            #expect(finished.wait(timeout: .now() + 60) == .success)
            finished.signal()
            return errors
        }
    }

    /// Pauses `run` once a few megabytes of `partial` are there and waits until it has stopped growing.
    private func pauseMidFile(_ run: Run, partial: URL) -> Int64 {
        let deadline = Date().addingTimeInterval(30)
        while fileSize(partial) < 4_000_000, Date() < deadline { usleep(500) }
        run.progress.pause()
        var arrived = fileSize(partial)
        while true {
            Thread.sleep(forTimeInterval: 0.2)
            let now = fileSize(partial)
            if now == arrived { break }
            arrived = now
        }
        #expect(arrived >= 4_000_000 && arrived < Self.size, "paused at \(arrived) bytes")
        #expect(!run.isFinished)
        return arrived
    }

    /// The longest command sftp reads in one piece is 2046 bytes and a line break. A longer one would be
    /// cut, and its rest run as the next command, on this Mac if it starts with "!".
    @Test func commandsTooLongForSFTPAreRefusedBeforeAnythingRuns() throws {
        let s = try Sandbox()
        func command(_ length: Int) -> String { "-ls \"/" + String(repeating: "a", count: length - 7) + "\"" }
        let last = "!touch '\(s.root.path)/ran'"

        #expect(command(2046).utf8.count == 2046)
        try SFTP.run(SFTP.loopbackHost, [command(2046), last])
        #expect(s.exists("ran")) // sftp took it as one command and went on to the next

        try FileManager.default.removeItem(at: s.root.appendingPathComponent("ran"))
        #expect(throws: SFTPError.self) { try SFTP.run(SFTP.loopbackHost, [last, self.longer(command(2046))]) }
        // Bytes count, not characters.
        #expect(throws: SFTPError.self) {
            try SFTP.run(SFTP.loopbackHost, [last, "-ls \"/" + String(repeating: "ö", count: 1100) + "\""])
        }
        #expect(!s.exists("ran"))
    }

    private func longer(_ command: String) -> String { command.dropLast() + "a\"" }

    @Test func anOverlongRemotePathRunsNothingOnThisMac() throws {
        let s = try Sandbox()
        let touch = "touch \(s.root.path)/PWNED"
        func path(after command: String) -> URL {
            .remote(host: SFTP.loopbackHost, path: hostilePath(below: s.root.path, command: touch, at: 2047 - command.utf8.count))
        }
        // "-mkdir" goes on after an error, like the listing of search results.
        #expect(throws: SFTPError.self) { try SFTP.makeDirectory(path(after: #"-mkdir ""#)) }
        let file = try s.file("a.txt")
        let item = try #require(try Transfers.item(at: file))
        #expect(throws: SFTPError.self) {
            try SFTP.upload([FileCopy(from: file, to: path(after: #"-mkdir ""#).child("a.txt"), size: item.size, modified: item.modified)],
                            creating: [path(after: #"-mkdir ""#)], host: SFTP.loopbackHost, progress: TransferProgress())
        }
        // Too long to ask about is not the same as "not there".
        #expect(throws: SFTPError.self) { try SFTP.isDirectory(path(after: #"cd ""#)) }
        #expect(throws: SFTPError.self) { try SFTP.list(path(after: #"ls -lan ""#), showHidden: true) }
        #expect(!s.exists("PWNED"))
    }

    @Test func pausedUploadResumesWithoutSendingTheBeginningAgain() throws {
        let s = try Sandbox()
        let source = s.root.appendingPathComponent("src/big 'file' & co.bin")
        try writeBigFile(source)
        let target = try s.dir("dst").appendingPathComponent(source.lastPathComponent)
        let run = Run(.copy, try Transfers.plan(sources: [source], destination: remote(target.deletingLastPathComponent())))
        _ = pauseMidFile(run, partial: target)
        #expect(run.progress.snapshot.isPaused)
        // Mark what has arrived: if the mark survives, those bytes were not sent again.
        try overwrite(target, with: 0xEE)
        run.progress.resume()
        #expect(run.wait().isEmpty, "\(run.errors)")
        #expect(try head(target) == Data(repeating: 0xEE, count: 16))
        #expect(try sameContent(source, target, after: 16))
        #expect(run.progress.snapshot.doneBytes == Self.size && run.progress.snapshot.totalBytes == Self.size)
    }

    @Test func pausedDownloadResumesWithoutFetchingTheBeginningAgain() throws {
        let s = try Sandbox()
        let source = s.root.appendingPathComponent("src/big.bin")
        try writeBigFile(source)
        // Not modified just now: a remote file that fresh is not resumed (see the next test).
        try setModified(source, Date().addingTimeInterval(-3600))
        let target = try s.dir("dst").appendingPathComponent("big.bin")
        let run = Run(.copy, try Transfers.plan(sources: [remote(source)], destination: target.deletingLastPathComponent()))
        _ = pauseMidFile(run, partial: target)
        try overwrite(target, with: 0xDD)
        run.progress.resume()
        #expect(run.wait().isEmpty, "\(run.errors)")
        #expect(try head(target) == Data(repeating: 0xDD, count: 16))
        #expect(try sameContent(source, target, after: 16))
        #expect(run.progress.snapshot.doneBytes == Self.size)
    }

    /// A remote listing shows minutes: a remote source rewritten during the pause, with the same size and
    /// within the same listed minute, looks unchanged. Having been modified around the time of the
    /// inventory, it is not resumed but fetched again, so the target is the new version, not a mix.
    @Test func freshRemoteSourceRewrittenWithinTheSameMinuteIsFetchedAgain() throws {
        let s = try Sandbox()
        let source = s.root.appendingPathComponent("src/big.bin")
        try writeBigFile(source)
        let listedDate = try #require(try Transfers.item(at: source)?.modified)
        let target = try s.dir("dst").appendingPathComponent("big.bin")
        let run = Run(.move, try Transfers.plan(sources: [remote(source)], destination: target.deletingLastPathComponent()))
        _ = pauseMidFile(run, partial: target)
        try writeBigFile(source, seed: 1)
        try setModified(source, listedDate) // as far as a listing can tell, nothing happened
        let reference = s.root.appendingPathComponent("reference.bin")
        try FileManager.default.copyItem(at: source, to: reference)
        run.progress.resume()
        #expect(run.wait().isEmpty, "\(run.errors)")
        #expect(try sameContent(reference, target))
        #expect(!s.exists("src/big.bin"))
    }

    /// A move deletes a source file only if it is still the file that was copied: one edited after its
    /// copy (here during a pause later in the job) stays, and is reported.
    @Test func sourceEditedAfterItWasCopiedSurvivesTheMove() throws {
        let s = try Sandbox()
        let source = try s.dir("src/folder")
        try s.file("src/folder/a.txt", "A"); try s.file("src/folder/z.txt", "Z")
        try writeBigFile(source.appendingPathComponent("big.bin"))
        let target = try s.dir("dst")
        let run = Run(.move, try Transfers.plan(sources: [source], destination: remote(target)))
        _ = pauseMidFile(run, partial: target.appendingPathComponent("folder/big.bin"))
        #expect(s.read("dst/folder/a.txt") == "A")
        try s.file("src/folder/a.txt", "A, edited later")
        run.progress.resume()
        let errors = run.wait()
        #expect(errors.map(\.description) == ["a.txt: Changed during the move, kept."], "\(errors)")
        #expect(s.read("src/folder/a.txt") == "A, edited later")
        #expect(!s.exists("src/folder/big.bin") && !s.exists("src/folder/z.txt"))
        #expect(s.read("dst/folder/z.txt") == "Z")

        // The same from a remote source, where one listing of the tree tells what changed.
        try s.file("back/folder/keep.txt", "old"); try s.file("back/folder/sub/go.txt", "go")
        try setModified(s.root.appendingPathComponent("back/folder/keep.txt"), Date().addingTimeInterval(-7200))
        try setModified(s.root.appendingPathComponent("back/folder/sub/go.txt"), Date().addingTimeInterval(-7200))
        let back = Run(.move, try Transfers.plan(sources: [remote(s.root.appendingPathComponent("back/folder"))],
                                                destination: try s.dir("home")), paused: true)
        Thread.sleep(forTimeInterval: 0.5) // long enough for the inventory
        try s.file("back/folder/keep.txt", "new, longer")
        back.progress.resume()
        let backErrors = back.wait()
        // keep.txt is no longer the file of the inventory: whatever was copied of it, the source stays.
        #expect(backErrors.map(\.description) == ["keep.txt: Changed during the move, kept."], "\(backErrors)")
        #expect(s.read("back/folder/keep.txt") == "new, longer")
        #expect(!s.exists("back/folder/sub/go.txt") && !s.exists("back/folder/sub") && s.read("home/folder/sub/go.txt") == "go")
    }

    /// Moving within one remote machine is a rename that replaces nothing; an overwrite the user chose
    /// removes the target first. Renaming to another case of the same name still works.
    @Test func remoteMoveOnOneMachineRenames() throws {
        let s = try Sandbox()
        let a = try s.file("r/a.txt", "new"); try s.file("r/there/a.txt", "old")
        let there = s.root.appendingPathComponent("r/there")
        var errors = Transfers.transfer(.move, plan: try Transfers.plan(sources: [remote(a)], destination: remote(there)),
                                        policy: .overwrite)
        #expect(errors.isEmpty, "\(errors)")
        #expect(s.read("r/there/a.txt") == "new" && !s.exists("r/a.txt"))

        let renamed = remote(there.appendingPathComponent("A.TXT"))
        errors = Transfers.transfer(.move, plan: [(remote(there.appendingPathComponent("a.txt")), renamed)], policy: .skip)
        #expect(errors.isEmpty, "\(errors)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: there.path) == ["A.TXT"])
    }

    /// A move of a folder, paused in its big file: nothing after that file is sent while paused, the
    /// source stays complete, and a file added to the source during the pause is not deleted with it.
    @Test func pausedMoveKeepsItsSourceAndSendsNoLaterFiles() throws {
        let s = try Sandbox()
        let source = try s.dir("src/folder")
        try s.file("src/folder/a.txt", "A"); try s.file("src/folder/z.txt", "Z"); try s.file("src/folder/sub/deep.txt", "D")
        try writeBigFile(source.appendingPathComponent("big.bin"))
        let reference = s.root.appendingPathComponent("reference.bin")
        try FileManager.default.copyItem(at: source.appendingPathComponent("big.bin"), to: reference)
        let target = try s.dir("dst")
        let run = Run(.move, try Transfers.plan(sources: [source], destination: remote(target)))
        let arrived = pauseMidFile(run, partial: target.appendingPathComponent("folder/big.bin"))

        #expect(s.read("dst/folder/a.txt") == "A")
        #expect(!s.exists("dst/folder/z.txt") && !s.exists("dst/folder/sub/deep.txt"))
        #expect(s.exists("src/folder/a.txt") && fileSize(source.appendingPathComponent("big.bin")) == Self.size)
        try s.file("src/folder/sub/added later.txt", "keep me")
        Thread.sleep(forTimeInterval: 0.3)
        #expect(fileSize(target.appendingPathComponent("folder/big.bin")) == arrived)
        #expect(!s.exists("dst/folder/z.txt"))

        run.progress.resume()
        #expect(run.wait().isEmpty, "\(run.errors)")
        #expect(try sameContent(reference, target.appendingPathComponent("folder/big.bin")))
        #expect(s.read("dst/folder/z.txt") == "Z" && s.read("dst/folder/sub/deep.txt") == "D")
        // The moved files are gone; the newcomer and the folders that hold it stay.
        #expect(!s.exists("src/folder/a.txt") && !s.exists("src/folder/big.bin") && !s.exists("src/folder/z.txt"))
        #expect(!s.exists("src/folder/sub/deep.txt"))
        #expect(s.read("src/folder/sub/added later.txt") == "keep me")
    }

    /// Resuming appends to the partial file, so a source that changed during the pause starts over.
    @Test func sourceChangedDuringThePauseIsSentFromTheStart() throws {
        let s = try Sandbox()
        let source = s.root.appendingPathComponent("src/big.bin")
        try writeBigFile(source)
        let target = try s.dir("dst").appendingPathComponent("big.bin")
        let run = Run(.copy, try Transfers.plan(sources: [source], destination: remote(target.deletingLastPathComponent())))
        _ = pauseMidFile(run, partial: target)
        try writeBigFile(source, seed: 1) // same size, other content, newer date
        run.progress.resume()
        #expect(run.wait().isEmpty, "\(run.errors)")
        #expect(try sameContent(source, target))
    }

    @Test func cancelRemovesThePartialFileOnly() throws {
        let s = try Sandbox()
        try s.file("src/folder/a.txt", "A")
        let source = s.root.appendingPathComponent("src/folder")
        try writeBigFile(source.appendingPathComponent("big.bin"))
        let target = try s.dir("dst")

        // Cancelled while running …
        var run = Run(.copy, try Transfers.plan(sources: [source], destination: remote(target)))
        let partial = target.appendingPathComponent("folder/big.bin")
        let deadline = Date().addingTimeInterval(30)
        while fileSize(partial) < 4_000_000, Date() < deadline { usleep(500) }
        run.progress.cancel()
        #expect(run.wait().isEmpty, "\(run.errors)")
        #expect(!s.exists("dst/folder/big.bin") && s.read("dst/folder/a.txt") == "A")

        // … and while paused.
        try FileManager.default.removeItem(at: target.appendingPathComponent("folder"))
        run = Run(.copy, try Transfers.plan(sources: [source], destination: remote(target)))
        _ = pauseMidFile(run, partial: partial)
        run.progress.cancel()
        #expect(run.wait().isEmpty, "\(run.errors)")
        #expect(!s.exists("dst/folder/big.bin") && s.read("dst/folder/a.txt") == "A")
        #expect(run.progress.snapshot.doneBytes < run.progress.snapshot.totalBytes)
    }

    /// A copy between local folders, paused in the middle of a file. Cloning is off for it: a clone is instant.
    @Test func localCopyPausesMidFile() throws {
        Transfers.cloningEnabled.withLock { $0 = false }
        defer { Transfers.cloningEnabled.withLock { $0 = true } }
        let s = try Sandbox()
        let source = s.root.appendingPathComponent("src/big.bin")
        try writeBigFile(source)
        let target = try s.dir("dst").appendingPathComponent("big.bin")
        let run = Run(.copy, try Transfers.plan(sources: [source], destination: target.deletingLastPathComponent()))
        let arrived = pauseMidFile(run, partial: target)
        Thread.sleep(forTimeInterval: 0.3)
        #expect(fileSize(target) == arrived)
        run.progress.resume()
        #expect(run.wait().isEmpty, "\(run.errors)")
        #expect(try sameContent(source, target))
        #expect(run.progress.snapshot.doneBytes == Self.size)
    }

    /// A copy held by a pause reads on from the file it opened. If the source is replaced meanwhile (as
    /// editors do when saving), the result would be the old version: it is discarded and reported instead.
    @Test func localCopyOfASourceReplacedDuringThePauseIsDiscarded() throws {
        Transfers.cloningEnabled.withLock { $0 = false }
        defer { Transfers.cloningEnabled.withLock { $0 = true } }
        let s = try Sandbox()
        let source = s.root.appendingPathComponent("src/big.bin")
        try writeBigFile(source)
        let target = try s.dir("dst").appendingPathComponent("big.bin")
        let run = Run(.copy, try Transfers.plan(sources: [source], destination: target.deletingLastPathComponent()))
        _ = pauseMidFile(run, partial: target)
        let replacement = try s.file("src/replacement.tmp", "the new version")
        _ = try FileManager.default.replaceItemAt(source, withItemAt: replacement)
        run.progress.resume()
        let errors = run.wait()
        #expect(errors.count == 1 && errors.first?.message.contains("changed while being copied") == true, "\(errors)")
        #expect(!s.exists("dst/big.bin"))
        #expect(s.read("src/big.bin") == "the new version")
    }
}
