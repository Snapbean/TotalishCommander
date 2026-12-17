import Foundation
import Testing
@testable import TotalishCore

struct FileCommandTests {
    let folder = URL(fileURLWithPath: "/tmp/a folder", isDirectory: true)
    let other = URL(fileURLWithPath: "/tmp/other", isDirectory: true)
    let remote = URL.remote(host: "workserver", path: "/home/mira")
    let archive = URL.archive(URL(fileURLWithPath: "/tmp/a folder/files.tar.gz"), path: "sub")
    let zip = URL.archive(URL(fileURLWithPath: "/tmp/a folder/files.zip"), path: "sub")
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

    @Test func nothingIsChangedInsideAnArchiveThatIsNoZip() {
        // Files can be copied out of it, and that is all.
        #expect(applying(in: archive, other: other) == [.copy])
        #expect(applying(in: archive, other: remote) == [.copy])
    }

    @Test func nothingIsPutIntoAnArchiveThatIsNoZip() {
        #expect(applying(in: folder, other: archive) == [.delete, .edit, .rename, .multiRename, .newFolder])
        #expect(applying(in: zip, other: archive) == [.delete, .newFolder])
    }

    @Test func insideAZipEntriesAreDeletedAndFoldersCreated() {
        // Copied out as from any archive; not moved out, edited, renamed or packed.
        #expect(applying(in: zip, other: other) == [.copy, .delete, .newFolder])
        #expect(applying(in: zip, other: remote) == [.copy, .delete, .newFolder])
        #expect(applying(in: zip, other: results) == [.delete, .newFolder])
    }

    @Test func filesAreCopiedAndMovedIntoAZip() {
        // From a folder here or on another machine, and from search results; packing is between folders.
        let intoIt = Set(FileCommand.allCases).subtracting([.pack])
        #expect(applying(in: folder, other: zip) == intoIt)
        #expect(applying(in: remote, other: zip) == intoIt)
        #expect(applying(in: results, other: zip) == [.copy, .move, .delete, .edit, .rename])
        // Out of an archive into a zip: copied, like out of it to a folder.
        #expect(applying(in: archive, other: zip) == [.copy])
        #expect(applying(in: zip, other: zip) == [.copy, .delete, .newFolder])
    }

    @Test func searchResultsAreFilesButNoFolder() {
        // The files are the real ones: they can be copied, moved, deleted, edited and renamed where they are.
        #expect(applying(in: results, other: other) == [.copy, .move, .delete, .edit, .rename])
        // Nothing is copied or moved to a list of results.
        #expect(applying(in: folder, other: results) == [.delete, .edit, .rename, .multiRename, .newFolder])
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
        for source in [folder, remote, archive, zip, results] {
            for target in [other, remote, archive, zip, results] {
                #expect(FileDrop.allows(move: false, from: source, to: target) == FileCommand.copy.applies(in: source, other: target))
                #expect(FileDrop.allows(move: true, from: source, to: target) == FileCommand.move.applies(in: source, other: target))
            }
        }
        // Out of an archive files are copied, never moved; nothing is dropped into search results or into
        // an archive, unless that is a zip.
        #expect(FileDrop.allows(move: false, from: archive, to: other))
        #expect(!FileDrop.allows(move: true, from: archive, to: other))
        #expect(!FileDrop.allows(move: true, from: zip, to: other))
        #expect(!FileDrop.allows(move: false, from: folder, to: archive))
        #expect(FileDrop.allows(move: false, from: folder, to: zip) && FileDrop.allows(move: true, from: remote, to: zip))
        #expect(!FileDrop.allows(move: false, from: folder, to: results))
        #expect(FileDrop.allows(move: true, from: results, to: remote))
    }

    @Test func filesFromAnotherAppAreDroppedIntoFoldersOnly() {
        for move in [false, true] {
            #expect(FileDrop.allows(move: move, from: nil, to: other))
            #expect(FileDrop.allows(move: move, from: nil, to: remote))
            #expect(!FileDrop.allows(move: move, from: nil, to: archive))
            #expect(FileDrop.allows(move: move, from: nil, to: zip))
            #expect(!FileDrop.allows(move: move, from: nil, to: results))
        }
    }
}
