import Foundation

/// How much space a folder takes up on its disk, everything below it included: allocated blocks, like `du`,
/// not the sum of the file lengths. What can't be read is left out.
public enum FolderSize {
    /// Measures `folder` and waits for it. Blocks: call it off the main thread.
    /// Cancelling `progress` stops it; the call then throws.
    public static func measure(_ folder: URL, progress: TransferProgress? = nil) throws -> Int64 {
        // Inside an archive: the lengths of the files, from its index.
        if folder.isArchive { return try Archive.listTree(folder).reduce(0) { $0 + $1.size } }
        return folder.isRemote ? try remote(folder, progress: progress) : try local(folder, progress: progress)
    }

    /// Walks the tree. Symlinks below count as themselves, they are not followed, and neither are volumes mounted
    /// below. A folder that is itself a symlink is measured where it points: the panel lists it as that folder.
    private static func local(_ folder: URL, progress: TransferProgress?) throws -> Int64 {
        let folder = folder.resolvingSymlinksInPath()
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey]
        // A subfolder that can't be read is skipped; the folder itself failing is an error.
        var failure: Error?
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) { url, error in
            if url.standardizedFileURL.path == folder.standardizedFileURL.path { failure = error }
            return true
        }
        var total: Int64 = 0
        var more = true
        while more {
            // The pool keeps a walk over millions of files from piling up temporary objects.
            more = try autoreleasepool {
                try progress?.checkCancelled()
                guard let url = walker?.nextObject() as? URL else { return false }
                total += Int64((try? url.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0)
                return true
            }
        }
        if let failure { throw failure }
        return total
    }

    /// Run in the folder itself, so the total is the line "<kilobytes><tab>." whatever the folder is called.
    /// `-s`, `-k` and `-x` mean the same to GNU, BSD and BusyBox `du`; `-x` stays on the folder's file system,
    /// as the local walk does. `command` skips an alias or function called du. The complaints about unreadable
    /// subfolders are dropped, so that they can't push the total beyond what `Shell.run` keeps of the output.
    static let duCommand = "command du -skx . 2>/dev/null"

    private static func remote(_ folder: URL, progress: TransferProgress?) throws -> Int64 {
        let result = try Shell.run(duCommand, in: folder, progress: progress)
        try progress?.checkCancelled()
        // No total: the folder is gone or unreadable, or the machine has no `du` (Windows).
        guard let size = parseDu(result.output) else {
            let said = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw SFTPError(message: "Cannot measure \(folder.displayPath):\n\(said.isEmpty ? "du printed no size" : said)")
        }
        return size
    }

    /// The total in bytes from what `du -sk .` printed. Anything else in the output (a shell's greeting, du's
    /// complaints where they aren't dropped) is skipped: only a line that is exactly a number and "." counts.
    static func parseDu(_ output: String) -> Int64? {
        for line in output.split(whereSeparator: \.isNewline).reversed() {
            guard let match = line.wholeMatch(of: /(\d+)[ \t]+\./), let kilobytes = Int64(match.1) else { continue }
            let (bytes, overflow) = kilobytes.multipliedReportingOverflow(by: 1024)
            return overflow ? nil : bytes
        }
        return nil
    }
}
