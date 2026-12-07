import Foundation
import Testing
@testable import TotalishCore

struct FileCommandTests {
    let folder = URL(fileURLWithPath: "/tmp/a folder", isDirectory: true)
    let other = URL(fileURLWithPath: "/tmp/other", isDirectory: true)
    let remote = URL.remote(host: "workserver", path: "/home/mira")
    let archive = URL.archive(URL(fileURLWithPath: "/tmp/a folder/files.zip"), path: "sub")
    let results = URL.searchResults(in: URL(fileURLWithPath: "/tmp/a folder", isDirectory: true))

    private func applying(in active: URL, other: URL) -> Set<FileCommand> {
        Set(FileCommand.allCases.filter { $0.applies(in: active, other: other) })
    }

    @Test func everythingAppliesBetweenTwoLocalFolders() {
        #expect(applying(in: folder, other: other) == Set(FileCommand.allCases))
    }

    @Test func aRemotePanelOnlyRulesOutPacking() {
        let allButPack = Set(FileCommand.allCases).subtracting([.pack])
        #expect(applying(in: remote, other: other) == allButPack)
        #expect(applying(in: folder, other: remote) == allButPack)
    }

    @Test func nothingIsChangedInsideAnArchive() {
        // Files can be copied out of it, and that is all.
        #expect(applying(in: archive, other: other) == [.copy])
        #expect(applying(in: archive, other: remote) == [.copy])
    }

    @Test func nothingIsPutIntoAnArchive() {
        #expect(applying(in: folder, other: archive) == [.delete, .edit, .rename, .multiRename, .newFolder])
    }

    @Test func searchResultsAreFilesButNoFolder() {
        // The files are the real ones: they can be copied, moved, deleted, edited and renamed where they are.
        #expect(applying(in: results, other: other) == [.copy, .move, .delete, .edit, .rename])
        // Nothing is copied or moved to a list of results.
        #expect(applying(in: folder, other: results) == [.delete, .edit, .rename, .multiRename, .newFolder])
        #expect(applying(in: archive, other: results) == [])
    }
}
