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
        #expect(applying(in: folder, other: archive) == [.copyInPlace, .delete, .edit, .rename, .multiRename, .newFolder])
    }

    @Test func searchResultsAreFilesButNoFolder() {
        // The files are the real ones: they can be copied, moved, deleted, edited and renamed where they are.
        #expect(applying(in: results, other: other) == [.copy, .move, .delete, .edit, .rename])
        // Nothing is copied or moved to a list of results.
        #expect(applying(in: folder, other: results) == [.copyInPlace, .delete, .edit, .rename, .multiRename, .newFolder])
        #expect(applying(in: archive, other: results) == [])
    }

    // MARK: - Drag and drop

    @Test func aDragCarriesTheMarkedFilesOrElseTheDraggedOne() {
        let (a, b, c) = (folder.appendingPathComponent("a"), folder.appendingPathComponent("b"), folder.appendingPathComponent("c"))
        #expect(FileDrop.sources(marked: [], dragged: c) == [c])
        #expect(FileDrop.sources(marked: [a, b], dragged: c) == [a, b])
        #expect(FileDrop.sources(marked: [a, b], dragged: a) == [a, b])
    }

    @Test func aDropIsTakenWhereCopyOrMoveApply() {
        for source in [folder, remote, archive, results] {
            for target in [other, remote, archive, results] {
                #expect(FileDrop.allows(move: false, from: source, to: target) == FileCommand.copy.applies(in: source, other: target))
                #expect(FileDrop.allows(move: true, from: source, to: target) == FileCommand.move.applies(in: source, other: target))
            }
        }
        // Out of an archive files are copied, never moved; nothing is dropped into one or into search results.
        #expect(FileDrop.allows(move: false, from: archive, to: other))
        #expect(!FileDrop.allows(move: true, from: archive, to: other))
        #expect(!FileDrop.allows(move: false, from: folder, to: archive))
        #expect(!FileDrop.allows(move: false, from: folder, to: results))
        #expect(FileDrop.allows(move: true, from: results, to: remote))
    }

    @Test func filesFromAnotherAppAreDroppedIntoFoldersOnly() {
        for move in [false, true] {
            #expect(FileDrop.allows(move: move, from: nil, to: other))
            #expect(FileDrop.allows(move: move, from: nil, to: remote))
            #expect(!FileDrop.allows(move: move, from: nil, to: archive))
            #expect(!FileDrop.allows(move: move, from: nil, to: results))
        }
    }
}
