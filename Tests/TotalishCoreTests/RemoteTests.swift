import Foundation
import Testing
@testable import TotalishCore

@Test func parsesLocations() {
    let local = URL(fileURLWithPath: "/Users/mira/dev")
    let remote = URL.remote(host: "workserver", path: "/home/mira")

    #expect(Location.parse("workserver:/srv/data", relativeTo: local) == .remote(host: "workserver", path: "/srv/data"))
    #expect(Location.parse("workserver:", relativeTo: local) == .remote(host: "workserver", path: "/"))
    #expect(Location.parse("../x", relativeTo: remote) == .remote(host: "workserver", path: "/home/x"))
    #expect(Location.parse("/etc", relativeTo: remote) == .remote(host: "workserver", path: "/etc"))
    #expect(Location.parse("sub", relativeTo: local).path == "/Users/mira/dev/sub")
    #expect(Location.parse("/tmp", relativeTo: local).isRemote == false)
    // A drive letter is not a host.
    #expect(Location.parse("C:/x", relativeTo: local).isRemote == false)
}

@Test func remoteURLHelpers() {
    let url = URL.remote(host: "win11-parallels", path: "/C:/Users/mira/My Files")
    #expect(url.remotePath == "/C:/Users/mira/My Files")
    #expect(url.displayPath == "win11-parallels:/C:/Users/mira/My Files")
    #expect(url.parentDirectory == .remote(host: "win11-parallels", path: "/C:/Users/mira"))
    #expect(URL.remote(host: "h", path: "/").parentDirectory == nil)
    #expect(url.child("a b.txt").remotePath == "/C:/Users/mira/My Files/a b.txt")
    #expect(url.isSameMachine(as: .remote(host: "win11-parallels", path: "/")))
    #expect(!url.isSameMachine(as: .remote(host: "workserver", path: "/")))
    #expect(!url.isSameMachine(as: URL(fileURLWithPath: "/")))
}

@Test func parsesSFTPListing() throws {
    let now = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 23)))
    let dir = URL.remote(host: "workserver", path: "/home/mira")
    let output = """
        sftp> ls -lan "/home/mira"
        drwx--x---    ? 1000     1000         2174 Dec  5 22:56 /home/mira/.
        drwxr-xr-x    ? 0        0              8 Nov  1 10:00 /home/mira/..
        -rw-r--r--    ? 1000     1000          807 Jan 10  2025 /home/mira/.bashrc
        drwxr-xr-x    ? 1000     1000           40 Dec  1 09:15 /home/mira/My Projects
        -rw-r--r--    ? 1000     1000     12345678 Dec 24 18:00 /home/mira/old-xmas.mov
        lrwxrwxrwx    ? 1000     1000           11 Jun  3 08:00 /home/mira/data -> /mnt/data
        """
    let items = SFTPListing.parse(output, in: dir, now: now)
    #expect(items.map(\.name) == [".bashrc", "My Projects", "old-xmas.mov", "data"])
    #expect(items[0].isHidden && !items[0].isDirectory && items[0].size == 807)
    #expect(items[1].isDirectory && items[1].url == .remote(host: "workserver", path: "/home/mira/My Projects"))
    #expect(items[3].isSymlink && !items[3].isDirectory)

    let cal = Calendar.current
    #expect(cal.component(.year, from: items[0].modified!) == 2025)
    // "Dec 24 18:00" would be in the future for 2026 → it's from 2025.
    #expect(cal.component(.year, from: items[2].modified!) == 2025)
    #expect(cal.component(.year, from: items[1].modified!) == 2026)
}

@Test func keepsSFTPEntriesWithMonthsNotInEnglish() throws {
    // A server that ignores the locale ssh sends lists in its own language: the files stay, without a date.
    let dir = URL.remote(host: "workserver", path: "/home/mira")
    let output = """
        -rw-r--r--    ? 1000     1000          807 Dez 10  2025 /home/mira/rechnung.pdf
        -rw-r--r--    ? 1000     1000           12 ene  3 08:00 /home/mira/enero.txt
        -rw-r--r--    ? 1000     1000           12 Jun  3 08:00 /home/mira/june.txt
        -rw-r--r--    ? 1000     1000           12 J1n  3 08:00 /home/mira/broken.txt
        """
    let items = SFTPListing.parse(output, in: dir)
    #expect(items.map(\.name) == ["rechnung.pdf", "enero.txt", "june.txt"])
    #expect(items[0].modified == nil && items[0].size == 807 && items[0].isDateOnly)
    #expect(items[1].modified == nil)
    #expect(items[2].modified != nil)
}

/// ssh takes any socket in the folder for a connection that was already checked, so a folder that someone
/// else made or can write to must not be used.
@Test func sharesConnectionsOnlyInAPrivateFolder() throws {
    let s = try Sandbox()
    let mode = { (path: String) in try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int }
    let path = s.root.appendingPathComponent("tc").path
    #expect(SFTP.controlDirectory(at: path) == path)
    #expect(try mode(path) == 0o700)
    #expect(SFTP.controlDirectory(at: path) == path) // there already, from an earlier launch
    #expect(SFTP.controlDirectory(at: path, owner: getuid() + 1) == nil) // someone else's

    // Open to others: a socket may have been put there, so closing it now would not help.
    for open in [0o777, 0o770, 0o707, 0o755] {
        let path = try s.dir("open-\(open)").path
        try FileManager.default.setAttributes([.posixPermissions: open], ofItemAtPath: path)
        #expect(SFTP.controlDirectory(at: path) == nil)
        #expect(try mode(path) == open)
    }
    let link = s.root.appendingPathComponent("link").path
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
    #expect(SFTP.controlDirectory(at: link) == nil) // whoever made the link can point it elsewhere
    #expect(SFTP.controlDirectory(at: try s.file("file").path) == nil)
    #expect(SFTP.controlDirectory(at: s.root.appendingPathComponent("gone/tc").path) == nil)
}

@Test func withoutAPrivateFolderNoConnectionIsShared() {
    let shared = SFTP.sshOptions(sharingIn: "/tmp/tc-501"), alone = SFTP.sshOptions(sharingIn: nil)
    #expect(shared.contains("ControlMaster=auto") && shared.contains("ControlPath=/tmp/tc-501/%C"))
    #expect(alone.contains("ControlMaster=no") && alone.contains("ControlPath=none"))
    #expect(!alone.contains { $0.hasPrefix("ControlPersist") })
    #expect(alone.contains("BatchMode=yes") && shared.contains("BatchMode=yes"))
}

@Test func quotesSFTPPaths() throws {
    #expect(try SFTP.quote(#"/a b/"q"\x"#) == #""/a b/\"q\"\\x""#)
    // A quote or backslash and a combining accent are one Character; they must still be escaped.
    #expect(try SFTP.quote("a\"\u{301}b\\\u{301}c") == "\"a\\\"\u{301}b\\\\\u{301}c\"")
    // A line break cannot be quoted at all: what follows it would be a command of its own.
    for path in ["a\nb", "a\rb", "a\r\nb", "a\n!touch x\n"] {
        #expect(throws: SFTPError.self) { try SFTP.quote(path) }
    }
}

@Test func parsesTailscaleStatus() throws {
    let json = """
        {"Self": {"HostName": "studio-mac", "DNSName": "studio-mac.ts.net.", "OS": "macOS", "Online": true},
         "Peer": {
           "a": {"HostName": "Workserver", "DNSName": "workserver.tail.ts.net.", "OS": "linux", "Online": true},
           "b": {"HostName": "linuxpc", "DNSName": "linuxpc.tail.ts.net.", "OS": "linux", "Online": false},
           "c": {"HostName": "localhost", "DNSName": "iphone181.tail.ts.net.", "OS": "iOS", "Online": true},
           "d": {"HostName": "Mira’s MacBook Pro", "DNSName": "miras-macbook-pro-1.tail.ts.net.", "OS": "macOS", "Online": true}
         }}
        """
    let peers = try Tailscale.parse(Data(json.utf8))
    #expect(peers.map(\.host) == ["miras-macbook-pro-1", "workserver", "linuxpc"])
    #expect(peers[0].name == "Mira’s MacBook Pro" && peers[2].online == false)
}

/// End-to-end against a real machine. Opt-in: `TC_REMOTE_TEST_HOST=workserver swift test`
/// (Windows: also set `TC_REMOTE_TEST_DIR=/C:/Users/<you>/AppData/Local/Temp`).
/// Works only inside a fresh folder under that directory (default /tmp) and removes it afterwards.
@Test(.enabled(if: ProcessInfo.processInfo.environment["TC_REMOTE_TEST_HOST"] != nil))
func remoteRoundTrip() throws {
    let host = ProcessInfo.processInfo.environment["TC_REMOTE_TEST_HOST"]!
    let s = try Sandbox()
    try s.file("up/a.txt", "A"); try s.file("up/sub/b.txt", "B"); try s.file("up/sp ace 'q' & co.txt", "Q")
    let base = ProcessInfo.processInfo.environment["TC_REMOTE_TEST_DIR"] ?? "/tmp"
    let remoteRoot = URL.remote(host: host, path: "\(base)/tc-test-\(UUID().uuidString)")
    try SFTP.makeDirectory(remoteRoot.child("x/y"))
    defer { try? SFTP.remove(remoteRoot, isDirectory: true) }

    // Upload a folder (new target).
    let up = s.root.appendingPathComponent("up")
    let uploadProgress = TransferProgress()
    var errors = Transfers.transfer(.copy, plan: try Transfers.plan(sources: [up], destination: remoteRoot), policy: .skip,
                                    progress: uploadProgress)
    #expect(errors.isEmpty, "\(errors)")
    #expect(uploadProgress.snapshot.totalBytes == 3 && uploadProgress.snapshot.doneBytes == 3)
    let listed = try SFTP.list(remoteRoot.child("up"), showHidden: true).map(\.name).sorted()
    #expect(listed == ["..", "a.txt", "sp ace 'q' & co.txt", "sub"])

    // Upload again with a change: merge reports the conflicting file, skip keeps the old content.
    try s.file("up/a.txt", "A2"); try s.file("up/sub/c.txt", "C")
    let plan = try Transfers.plan(sources: [up], destination: remoteRoot)
    #expect(try Transfers.conflicts(in: plan).map(\.target.lastPathComponent).sorted() == ["a.txt", "b.txt", "sp ace 'q' & co.txt"])
    errors = Transfers.transfer(.copy, plan: plan, policy: .skip)
    #expect(errors.isEmpty, "\(errors)")
    #expect(try SFTP.item(at: remoteRoot.child("up/sub/c.txt")) != nil)
    #expect(try SFTP.item(at: remoteRoot.child("up/up")) == nil) // merged, not nested

    // Download with overwrite into an existing local folder.
    let down = try s.dir("down"); try s.file("down/up/a.txt", "stale")
    errors = Transfers.transfer(.copy, plan: try Transfers.plan(sources: [remoteRoot.child("up")], destination: down), policy: .overwrite)
    #expect(errors.isEmpty, "\(errors)")
    #expect(s.read("down/up/a.txt") == "A")   // remote still has the skipped original
    #expect(s.read("down/up/sub/c.txt") == "C")

    // Remote → remote on the same host: move is a rename; copy relays through this Mac.
    let relayProgress = TransferProgress()
    errors = Transfers.transfer(.copy, plan: try Transfers.plan(sources: [remoteRoot.child("up")], destination: remoteRoot.child("x")),
                                policy: .skip, progress: relayProgress)
    #expect(relayProgress.snapshot.totalBytes == 8 && relayProgress.snapshot.doneBytes == 8) // 4 bytes, relayed twice
    #expect(errors.isEmpty, "\(errors)")
    #expect(try SFTP.item(at: remoteRoot.child("x/up/sub/b.txt")) != nil)
    errors = Transfers.transfer(.move, plan: try Transfers.plan(sources: [remoteRoot.child("up")], destination: remoteRoot.child("x/y")), policy: .skip)
    #expect(errors.isEmpty, "\(errors)")
    #expect(try SFTP.item(at: remoteRoot.child("up")) == nil)
    #expect(try SFTP.item(at: remoteRoot.child("x/y/up/a.txt")) != nil)

    // Move remote → local removes the remote source.
    errors = Transfers.transfer(.move, plan: try Transfers.plan(sources: [remoteRoot.child("x/y/up")], destination: s.root.appendingPathComponent("moved")), policy: .skip)
    #expect(errors.isEmpty, "\(errors)")
    #expect(s.read("moved/sub/b.txt") == "B")
    #expect(try SFTP.item(at: remoteRoot.child("x/y/up")) == nil)

    // ⇧F5 on a remote panel: a copy under a new name next to the file, then both into a folder made for
    // them below the panel's folder. Same machine, so relayed through this Mac like the copy above.
    let panelFolder = remoteRoot.child("x/up")
    let inPlace = Location.parse("a (2).txt", relativeTo: panelFolder)
    #expect(inPlace == panelFolder.child("a (2).txt"))
    #expect(CopyInPlace.entry(of: panelFolder, holding: inPlace) == "a (2).txt")
    let inPlacePlan = try Transfers.plan(sources: [panelFolder.child("a.txt")], destination: inPlace)
    #expect(try Transfers.conflicts(in: inPlacePlan).isEmpty)
    let inPlaceProgress = TransferProgress()
    errors = Transfers.transfer(.copy, plan: inPlacePlan, policy: .skip, choices: [:], progress: inPlaceProgress)
    #expect(errors.isEmpty, "\(errors)")
    #expect(inPlaceProgress.snapshot.totalBytes == 2 && inPlaceProgress.snapshot.doneBytes == 2) // 1 byte, relayed twice
    #expect(try SFTP.item(at: inPlace)?.size == 1 && SFTP.item(at: panelFolder.child("a.txt"))?.size == 1)
    // The name is taken now: asked about, as in F5.
    #expect(try Transfers.conflicts(in: inPlacePlan).map(\.target) == [inPlace])
    // Another spelling of the own name is not overwritten, whatever the machine makes of case: both are kept.
    let respelled = try Transfers.plan(sources: [panelFolder.child("a.txt")], destination: panelFolder.child("A.TXT"))
    #expect(try Transfers.conflicts(in: respelled).isEmpty)
    errors = Transfers.transfer(.copy, plan: respelled, policy: .overwrite)
    #expect(errors.isEmpty, "\(errors)")
    // "a (2).txt" is there already, and names are passed over whatever their case.
    #expect(try SFTP.item(at: panelFolder.child("a.txt"))?.size == 1 && SFTP.item(at: panelFolder.child("A (3).TXT"))?.size == 1)
    try SFTP.remove(panelFolder.child("A (3).TXT"), isDirectory: false)
    let subfolder = Location.parse("backup/2026/", relativeTo: panelFolder)
    #expect(CopyInPlace.entry(of: panelFolder, holding: subfolder) == "backup")
    errors = Transfers.transfer(.copy, plan: try Transfers.plan(sources: [panelFolder.child("a.txt"), inPlace], destination: subfolder),
                                policy: .skip, choices: [:])
    #expect(errors.isEmpty, "\(errors)")
    #expect(try SFTP.list(panelFolder.child("backup/2026"), showHidden: true).map(\.name).sorted() == ["..", "a (2).txt", "a.txt"])

    // F5 from a remote panel to a local one: the dialog pre-fills the local panel's path and resolves
    // it against that panel. (Resolving it against the remote panel turned "/Users/…" into a remote path.)
    let localPanel = try s.dir("target-panel")
    let typed = Location.parse(localPanel.displayPath + "/", relativeTo: localPanel)
    #expect(!typed.isRemote)
    errors = Transfers.transfer(.copy, plan: try Transfers.plan(sources: [remoteRoot.child("x")], destination: typed), policy: .skip)
    #expect(errors.isEmpty, "\(errors)")
    #expect(s.read("target-panel/x/up/sub/b.txt") == "B")

    // Cancel mid-upload: finished files stay, the half-written one is removed, no error is reported.
    try s.file("cancel/a.txt", "A")
    let big = s.root.appendingPathComponent("cancel/zz-big.bin")
    try Data(count: 200 * 1024 * 1024).write(to: big) // big enough to still be running on a fast link
    let cancelProgress = TransferProgress()
    let cancelPlan = try Transfers.plan(sources: [s.root.appendingPathComponent("cancel")], destination: remoteRoot)
    let finished = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var cancelErrors: [TransferError] = []
    DispatchQueue.global().async {
        cancelErrors = Transfers.transfer(.copy, plan: cancelPlan, policy: .skip, progress: cancelProgress)
        finished.signal()
    }
    let deadline = Date().addingTimeInterval(60)
    while cancelProgress.snapshot.currentName != "zz-big.bin" {
        #expect(Date() < deadline); if Date() > deadline { break }
        Thread.sleep(forTimeInterval: 0.1)
    }
    Thread.sleep(forTimeInterval: 0.5) // let some of the big file arrive
    cancelProgress.cancel()
    #expect(finished.wait(timeout: .now() + 20) == .success)
    #expect(cancelErrors.isEmpty, "\(cancelErrors)")
    #expect(cancelProgress.snapshot.doneBytes < cancelProgress.snapshot.totalBytes)
    #expect(try SFTP.item(at: remoteRoot.child("cancel/a.txt")) != nil)
    #expect(try SFTP.item(at: remoteRoot.child("cancel/zz-big.bin")) == nil)

    // Delete is permanent and recursive.
    #expect(Transfers.delete([remoteRoot.child("x")]).isEmpty)
    #expect(try SFTP.item(at: remoteRoot.child("x")) == nil)
}

/// Pausing and resuming remote transfers, against a real machine. Opt-in like `remoteRoundTrip`
/// (same environment variables). The upload must arrive intact; of the download, the beginning of the
/// partial file is marked during the pause: if the mark is still there afterwards, it was not fetched again.
/// (`LoopbackTransferTests` shows the same for uploads, where the partial file is within reach.)
@Test(.enabled(if: ProcessInfo.processInfo.environment["TC_REMOTE_TEST_HOST"] != nil))
func remoteTransferResumesWithoutResendingCompletedData() throws {
    let host = ProcessInfo.processInfo.environment["TC_REMOTE_TEST_HOST"]!
    let base = ProcessInfo.processInfo.environment["TC_REMOTE_TEST_DIR"] ?? "/tmp"
    let s = try Sandbox()
    let remoteRoot = URL.remote(host: host, path: "\(base)/tc-resume-\(UUID().uuidString)")
    try SFTP.makeDirectory(remoteRoot)
    defer { try? SFTP.remove(remoteRoot, isDirectory: true) }

    // 200 MB, big enough to still be running on a fast link; every block differs, so a resume at the wrong offset shows.
    let megabyte = 1_048_576, size = Int64(200 * megabyte)
    let big = try s.file("up/big 'file' & co.bin", "")
    var block = Data((0..<megabyte).map { _ in UInt8.random(in: 0...255) })
    let out = try FileHandle(forWritingTo: big)
    for index in 0..<200 {
        block[0] = UInt8(index)
        try out.write(contentsOf: block)
    }
    try out.close()
    // An old date, which the upload keeps: a remote file modified around the time it is listed is never resumed.
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: big.path)

    /// Runs `plan`, pauses it once more than 5 MB are at the target, calls `whilePaused`, resumes and waits for the end.
    func transferWithPause(_ plan: Transfers.Plan, partialSize: @escaping () -> Int64,
                           whilePaused: () throws -> Void) throws -> TransferProgress {
        let progress = TransferProgress()
        let finished = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var errors: [TransferError] = []
        DispatchQueue.global().async {
            errors = Transfers.transfer(.copy, plan: plan, policy: .skip, progress: progress)
            finished.signal()
        }
        let deadline = Date().addingTimeInterval(60)
        while partialSize() < 5_000_000, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        progress.pause()
        // The transfer has stopped when the partial file no longer grows.
        var partial = partialSize()
        while true {
            Thread.sleep(forTimeInterval: 1)
            let now = partialSize()
            if now == partial { break }
            partial = now
        }
        #expect(partial >= 5_000_000 && partial < size, "paused at \(partial) bytes")
        #expect(finished.wait(timeout: .now()) == .timedOut)
        try whilePaused()
        progress.resume()
        #expect(finished.wait(timeout: .now() + 300) == .success)
        #expect(errors.isEmpty, "\(errors)")
        #expect(progress.snapshot.totalBytes == size && progress.snapshot.doneBytes == size)
        #expect(partialSize() == size)
        return progress
    }

    // Upload, paused midway.
    let remoteBig = remoteRoot.child(big.lastPathComponent)
    _ = try transferWithPause(try Transfers.plan(sources: [big], destination: remoteRoot),
                              partialSize: { ((try? SFTP.size(of: remoteBig)) ?? nil) ?? 0 },
                              whilePaused: {})

    // Download, paused midway. The first bytes of the partial file are marked during the pause and stay marked.
    let down = try s.dir("down").appendingPathComponent(big.lastPathComponent)
    _ = try transferWithPause(try Transfers.plan(sources: [remoteBig], destination: down.deletingLastPathComponent()),
                              partialSize: { ((try? FileManager.default.attributesOfItem(atPath: down.path))?[.size] as? Int64) ?? 0 },
                              whilePaused: {
                                  let handle = try FileHandle(forUpdating: down)
                                  try handle.write(contentsOf: Data(repeating: 0xDD, count: 16))
                                  try handle.close()
                              })

    let sent = try Data(contentsOf: big, options: .alwaysMapped)
    let received = try Data(contentsOf: down, options: .alwaysMapped)
    #expect(received.count == Int(size))
    #expect(received.prefix(16) == Data(repeating: 0xDD, count: 16)) // not downloaded again
    #expect(received.dropFirst(16) == sent.dropFirst(16)) // both ways, everything after the pauses arrived intact
}

@Test func parsesBatchedListingsOfSeveralFolders() {
    let root = URL.remote(host: "h", path: "/data")
    let output = """
        sftp> ls -lan "/data"
        drwxr-xr-x    ? 1000     1000           40 Dec  1 09:15 /data/a
        -rw-r--r--    ? 1000     1000           10 Dec  1 09:15 /data/top.txt
        sftp> ls -lan "/data/a"
        -rw-r--r--    ? 1000     1000           20 Dec  1 09:15 /data/a/inner.txt
        """
    let items = SFTPListing.parse(output, in: root)
    #expect(items.map(\.url.remotePath) == ["/data/a", "/data/top.txt", "/data/a/inner.txt"])
    #expect(items[2].name == "inner.txt" && items[2].size == 20)
}

/// F4 on a remote file. Opt-in like `remoteRoundTrip` (same environment variables).
@Test(.enabled(if: ProcessInfo.processInfo.environment["TC_REMOTE_TEST_HOST"] != nil))
func remoteEditUploadsSavesAndDetectsConflicts() throws {
    let host = ProcessInfo.processInfo.environment["TC_REMOTE_TEST_HOST"]!
    let base = ProcessInfo.processInfo.environment["TC_REMOTE_TEST_DIR"] ?? "/tmp"
    let s = try Sandbox()
    let remoteRoot = URL.remote(host: host, path: "\(base)/tc-edit-\(UUID().uuidString)")
    try SFTP.makeDirectory(remoteRoot)
    defer { try? SFTP.remove(remoteRoot, isDirectory: true) }
    let remoteFile = remoteRoot.child("notes.txt")
    try s.file("seed/notes.txt", "v1")
    try SFTP.upload(file: s.root.appendingPathComponent("seed/notes.txt"), to: remoteFile)

    let edit = try RemoteEdit(remote: remoteFile, folder: s.root.appendingPathComponent("edit"))
    #expect(s.read("edit/notes.txt") == "v1")
    #expect(try edit.sync() == .unchanged)

    // Save locally → uploaded.
    Thread.sleep(forTimeInterval: 1.1) // make sure the modification date moves
    try s.file("edit/notes.txt", "v2 local")
    #expect(try edit.sync() == .uploaded)
    let check = s.root.appendingPathComponent("check.txt")
    try SFTP.download(remoteFile, to: check)
    #expect(s.read("check.txt") == "v2 local")

    // Someone else changes the server copy; our next save must not silently overwrite it.
    try s.file("other/notes.txt", "v3 from someone else")
    try SFTP.upload(file: s.root.appendingPathComponent("other/notes.txt"), to: remoteFile)
    Thread.sleep(forTimeInterval: 1.1)
    try s.file("edit/notes.txt", "v4 local")
    #expect(try edit.sync() == .remoteChanged)
    try? FileManager.default.removeItem(at: check)
    try SFTP.download(remoteFile, to: check)
    #expect(s.read("check.txt") == "v3 from someone else")

    // Declining keeps the server copy until the next save; forcing overwrites.
    edit.skipCurrentChanges()
    #expect(try edit.sync() == .unchanged)
    Thread.sleep(forTimeInterval: 1.1)
    try s.file("edit/notes.txt", "v5 local")
    #expect(try edit.sync(force: true) == .uploaded)
    try? FileManager.default.removeItem(at: check)
    try SFTP.download(remoteFile, to: check)
    #expect(s.read("check.txt") == "v5 local")
}

/// Marking and filtering by pattern on a real remote listing. Opt-in like `remoteRoundTrip` (same environment variables).
@Test(.enabled(if: ProcessInfo.processInfo.environment["TC_REMOTE_TEST_HOST"] != nil))
func remoteListingMatchesPatterns() throws {
    let host = ProcessInfo.processInfo.environment["TC_REMOTE_TEST_HOST"]!
    let base = ProcessInfo.processInfo.environment["TC_REMOTE_TEST_DIR"] ?? "/tmp"
    let s = try Sandbox()
    for name in ["a.jpg", "B.JPG", "sp ace 'q' & co.jpg", "report-1.txt", "notes.txt", "jpg/inner.txt"] {
        try s.file("pics/\(name)")
    }
    let remoteRoot = URL.remote(host: host, path: "\(base)/tc-pattern-\(UUID().uuidString)")
    try SFTP.makeDirectory(remoteRoot)
    defer { try? SFTP.remove(remoteRoot, isDirectory: true) }
    let errors = Transfers.transfer(.copy, plan: try Transfers.plan(sources: [s.root.appendingPathComponent("pics")],
                                                                    destination: remoteRoot), policy: .skip)
    #expect(errors.isEmpty, "\(errors)")

    let items = try SFTP.list(remoteRoot.child("pics"), showHidden: true)
    #expect(items.first?.isParentLink == true)
    func names(_ pattern: NamePattern) -> [String] { items.filter(pattern.matches).map(\.name).sorted() }
    #expect(names(NamePattern("*.jpg")) == ["B.JPG", "a.jpg", "sp ace 'q' & co.jpg"])
    #expect(names(NamePattern("sp ace*;report-?.txt")) == ["report-1.txt", "sp ace 'q' & co.jpg"])
    #expect(names(NamePattern("*")).count == items.count - 1) // everything but ".."
    #expect(names(NamePattern("jpg", containing: true)) == ["B.JPG", "a.jpg", "jpg", "sp ace 'q' & co.jpg"])
    #expect(names(NamePattern("*.png")).isEmpty)
}

/// "/" and a combining mark after it are one Character, yet the "/" still separates, also at the top.
@Test func parsesNamesStartingWithACombiningMark() {
    let root = URL.remote(host: "h", path: "/")
    let output = """
        sftp> ls -lan "/"
        -rw-r--r--    ? 1000     1000           10 Dec  1 09:15 /\u{301}top.txt
        """
    #expect(SFTPListing.parse(output, in: root, listed: [root]).map(\.url.remotePath) == ["/\u{301}top.txt"])
    #expect(URL.remote(host: "h", path: "/\u{301}x").remotePath == "/\u{301}x")
    #expect(Location.parse("/\u{301}x", relativeTo: URL.remote(host: "h", path: "/data")).remotePath == "/\u{301}x")
    #expect(Location.parse("/\u{301}x", relativeTo: URL(fileURLWithPath: "/tmp")).path == "/\u{301}x")
}
