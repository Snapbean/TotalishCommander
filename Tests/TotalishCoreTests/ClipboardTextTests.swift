import Foundation
import Testing
@testable import TotalishCore

struct ClipboardTextTests {
    let local = [URL(fileURLWithPath: "/Users/mira/dev/a b.txt"), URL(fileURLWithPath: "/Users/mira/dev/sub", isDirectory: true)]

    @Test func oneFilePerLineInTheOrderGivenWithNoLineBreakAtTheEnd() {
        #expect(ClipboardText.names(of: local) == "a b.txt\nsub")
        #expect(ClipboardText.paths(of: local) == "/Users/mira/dev/a b.txt\n/Users/mira/dev/sub")
        #expect(ClipboardText.names(of: local.reversed()) == "sub\na b.txt")
    }

    @Test func aSingleFileIsJustItsNameOrPath() {
        #expect(ClipboardText.names(of: [local[0]]) == "a b.txt")
        #expect(ClipboardText.paths(of: [local[0]]) == "/Users/mira/dev/a b.txt")
    }

    @Test func noFilesGiveNoText() {
        #expect(ClipboardText.names(of: []) == "")
        #expect(ClipboardText.paths(of: []) == "")
    }

    @Test func aRemoteFileHasItsHostInFrontOfThePath() {
        let remote = [URL.remote(host: "workserver", path: "/home/mira/notes.txt"),
                      URL.remote(host: "workserver", path: "/home/mira/my docs")]
        #expect(ClipboardText.paths(of: remote) == "workserver:/home/mira/notes.txt\nworkserver:/home/mira/my docs")
        #expect(ClipboardText.names(of: remote) == "notes.txt\nmy docs")
    }

    @Test func aFileInAnArchiveIsTheArchivesPathAndThePathInside() {
        let archive = URL(fileURLWithPath: "/Users/mira/old files.zip")
        let inside = [URL.archive(archive, path: "docs/b.txt"), URL.archive(archive, path: "docs")]
        #expect(ClipboardText.paths(of: inside) == "/Users/mira/old files.zip/docs/b.txt\n/Users/mira/old files.zip/docs")
        #expect(ClipboardText.names(of: inside) == "b.txt\ndocs")
    }

    /// Names are copied as they are, not as a URL writes them.
    @Test(arguments: ["100% done?.txt", "a#b;c.txt", "Zürich & Genève.md", "日本語.txt", "tab\there", "50%25", ".hidden"])
    func oddNamesAreCopiedAsTheyAre(name: String) {
        let folder = URL(fileURLWithPath: "/Users/mira/dev", isDirectory: true)
        let remote = URL.remote(host: "workserver", path: "/home/mira")
        let archive = URL.archive(URL(fileURLWithPath: "/Users/mira/a.zip"), path: "docs")
        #expect(ClipboardText.names(of: [folder.child(name), remote.child(name), archive.child(name)])
            == "\(name)\n\(name)\n\(name)")
        #expect(ClipboardText.paths(of: [folder.child(name), remote.child(name), archive.child(name)])
            == "/Users/mira/dev/\(name)\nworkserver:/home/mira/\(name)\n/Users/mira/a.zip/docs/\(name)")
    }
}
