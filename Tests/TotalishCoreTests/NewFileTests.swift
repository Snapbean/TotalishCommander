import Foundation
import Testing
@testable import TotalishCore

/// ⇧F4: an empty file is created where none is, and what is there stays as it is. The remote half runs
/// with the real sftp client against a local sftp-server process (`SFTP.loopbackUsers`).
@Suite final class NewFileTests {
    init() {
        SFTP.loopbackUsers.withLock { $0 += 1 }
    }

    deinit {
        SFTP.loopbackUsers.withLock { $0 -= 1 }
    }

    private func remote(_ url: URL) -> URL { .remote(host: SFTP.loopbackHost, path: url.path) }

    private func size(_ url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64
    }

    @Test(arguments: [false, true])
    func aNewFileIsCreatedEmpty(overSFTP: Bool) throws {
        let s = try Sandbox()
        let file = s.root.appendingPathComponent("notes.txt")
        #expect(try Transfers.makeFile(overSFTP ? remote(file) : file))
        #expect(size(file) == 0)
        // Nothing but the file is left in the folder.
        #expect(try FileManager.default.contentsOfDirectory(atPath: s.root.path) == ["notes.txt"])
    }

    @Test(arguments: [false, true])
    func theFoldersOnTheWayAreCreatedLikeNewFolderDoes(overSFTP: Bool) throws {
        let s = try Sandbox()
        try s.file("a/there.txt", "kept")
        let file = s.root.appendingPathComponent("a/b/c/new file.txt")
        #expect(try Transfers.makeFile(overSFTP ? remote(file) : file))
        #expect(size(file) == 0)
        #expect(s.read("a/there.txt") == "kept")
    }

    @Test(arguments: [false, true])
    func anExistingFileIsLeftAsItIs(overSFTP: Bool) throws {
        let s = try Sandbox()
        let file = try s.file("notes.txt", "written before")
        let then = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: then], ofItemAtPath: file.path)

        #expect(try !Transfers.makeFile(overSFTP ? remote(file) : file))

        #expect(s.read("notes.txt") == "written before")
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date == then)
        #expect(try FileManager.default.contentsOfDirectory(atPath: s.root.path) == ["notes.txt"])
    }

    @Test(arguments: [false, true])
    func aFolderOfThatNameIsAnError(overSFTP: Bool) throws {
        let s = try Sandbox()
        let folder = try s.dir("docs")
        try s.file("docs/in.txt", "kept")
        #expect(throws: (any Error).self) { try Transfers.makeFile(overSFTP ? self.remote(folder) : folder) }
        #expect(s.read("docs/in.txt") == "kept")
    }

    @Test(arguments: [false, true])
    func aFileOnTheWayIsAnError(overSFTP: Bool) throws {
        let s = try Sandbox()
        let file = try s.file("notes.txt", "kept").appendingPathComponent("below.txt")
        #expect(throws: (any Error).self) { try Transfers.makeFile(overSFTP ? self.remote(file) : file) }
        #expect(s.read("notes.txt") == "kept")
    }

    /// Over SFTP there is a moment between the look at the name and the creation. A file that turns up
    /// in it is kept: the empty one is put in place by a rename that replaces nothing.
    @Test func aFileThatTurnsUpWhileTheNewOneIsSentIsKept() throws {
        let s = try Sandbox()
        let file = s.root.appendingPathComponent("notes.txt")
        let created = try SFTP.makeFile(remote(file)) { try s.file("notes.txt", "written meanwhile") }
        #expect(!created)
        #expect(s.read("notes.txt") == "written meanwhile")
        // The empty file that was sent under another name is gone again.
        #expect(try FileManager.default.contentsOfDirectory(atPath: s.root.path) == ["notes.txt"])
    }

    /// A folder that turns up there is not a file to edit: an error, and nothing is left behind.
    @Test func aFolderThatTurnsUpWhileTheNewFileIsSentIsAnError() throws {
        let s = try Sandbox()
        let file = s.root.appendingPathComponent("notes.txt")
        #expect(throws: SFTPError.self) { try SFTP.makeFile(self.remote(file)) { _ = try s.dir("notes.txt") } }
        #expect(try FileManager.default.contentsOfDirectory(atPath: s.root.path) == ["notes.txt"])
        #expect(FileOperations.isDirectory(file))
    }

    // MARK: - Where the cursor goes

    @Test func theCursorGoesToTheFileOrToTheFirstFolderOnTheWay() {
        let folder = URL(fileURLWithPath: "/tmp/a folder", isDirectory: true)
        #expect(folder.entry(towards: folder.appendingPathComponent("new.txt")) == "new.txt")
        #expect(folder.entry(towards: folder.appendingPathComponent("sub/deeper/new.txt")) == "sub")
        #expect(folder.entry(towards: URL(fileURLWithPath: "/tmp/elsewhere/new.txt")) == nil)
        #expect(folder.entry(towards: URL(fileURLWithPath: "/tmp/a folder 2/new.txt")) == nil) // not a prefix by name
        #expect(folder.entry(towards: folder) == nil)
        #expect(URL(fileURLWithPath: "/").entry(towards: URL(fileURLWithPath: "/tmp/new.txt")) == "tmp")
    }

    @Test func theCursorStaysWhenTheFileIsOnAnotherMachine() {
        let here = URL.remote(host: "workserver", path: "/home/mira")
        #expect(here.entry(towards: here.child("new.txt")) == "new.txt")
        #expect(here.entry(towards: here.child("sub").child("new.txt")) == "sub")
        #expect(here.entry(towards: .remote(host: "other", path: "/home/mira/new.txt")) == nil)
        #expect(here.entry(towards: URL(fileURLWithPath: "/home/mira/new.txt")) == nil)
        #expect(URL(fileURLWithPath: "/home/mira").entry(towards: here.child("new.txt")) == nil)
    }
}
