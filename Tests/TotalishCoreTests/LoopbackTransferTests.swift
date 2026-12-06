import Foundation
import Testing
@testable import TotalishCore

/// Pause, resume and cancel with the real sftp client, against a local sftp-server process instead of
/// ssh (`SFTP.loopbackEnabled`): "remote" paths are folders of the sandbox. One at a time: the tests
/// move a few hundred megabytes each and depend on catching a transfer mid-file.
@Suite(.serialized) struct LoopbackTransferTests {
    private static let megabyte = 1_048_576
    private static let size = Int64(256 * megabyte)

    init() {
        SFTP.loopbackEnabled.withLock { $0 = true }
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

        init(_ kind: TransferKind, _ plan: Transfers.Plan) {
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
}
