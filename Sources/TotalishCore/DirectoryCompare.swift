import Foundation

/// Compares two folders and plans how to bring them in line: local ↔ local, local ↔ remote and
/// remote ↔ remote. The comparison is pure logic over two listings; files are told apart by size and
/// modification date, never by content.
public enum DirectoryCompare {
    public enum Difference: Sendable {
        /// Exists on one side only. A folder stands for everything in it.
        case onlyLeft, onlyRight
        /// On both sides, modified later on this one.
        case newerLeft, newerRight
        /// On both sides with the same date but another size, or a file on one side and a folder on the other.
        case different
    }

    public enum Action: Sendable {
        case copyToRight, copyToLeft, skip
        /// Removes an entry that exists on one side only. Never a default: only the user chooses it.
        case delete
    }

    /// Which way a synchronization goes by default.
    public enum Mode: Sendable, CaseIterable {
        case both, leftToRight, rightToLeft
    }

    /// One difference between the two folders.
    public struct Entry: Sendable, Equatable {
        /// Relative to both folders: "sub/a.txt".
        public let path: String
        /// Where the entry is, or would be, on each side.
        public let leftURL: URL
        public let rightURL: URL
        public let left: FileItem?
        public let right: FileItem?
        public let difference: Difference
        /// What copying the entry would transfer, in bytes, per side: a folder counts with all it holds.
        public let leftSize: Int64
        public let rightSize: Int64
        /// Everything below a folder that exists on one side only, as it was listed (hidden names
        /// included): a delete removes exactly this.
        public let contents: [FileItem]

        /// A file on one side and a folder on the other: neither can replace the other.
        var isKindMismatch: Bool {
            guard let left, let right else { return false }
            return left.isDirectory != right.isDirectory
        }

        /// Whether `action` makes sense for this entry: a copy needs its source, a delete an entry
        /// without a counterpart.
        public func allows(_ action: Action) -> Bool {
            switch action {
            case .skip: true
            case .copyToRight: left != nil && !isKindMismatch
            case .copyToLeft: right != nil && !isKindMismatch
            case .delete: left == nil || right == nil
            }
        }

        /// What a synchronization does with this entry unless the user says otherwise: the missing and
        /// the older side get the other one's file, as far as `mode` goes that way. Never a delete.
        public func defaultAction(_ mode: Mode) -> Action {
            switch difference {
            case .onlyLeft, .newerLeft: mode == .rightToLeft ? .skip : .copyToRight
            case .onlyRight, .newerRight: mode == .leftToRight ? .skip : .copyToLeft
            case .different: .skip
            }
        }
    }

    /// Two folders can be compared when neither is the other one or lies inside it, whatever symlinks
    /// their local paths go through. The inside of an archive is not compared: it is read-only, so
    /// synchronizing could not write to it or delete from it. Neither are search results: they are no folder.
    public static func canCompare(_ a: URL, _ b: URL) -> Bool {
        guard !a.isArchive, !b.isArchive, !a.isSearch, !b.isSearch else { return false }
        guard a.isSameMachine(as: b) else { return true }
        func slash(_ url: URL) -> String {
            let path = Transfers.path(resolved(url))
            return path.hasSuffix("/") ? path : path + "/"
        }
        // By byte: a "/" and a combining mark after it are one Character, yet the "/" still separates.
        return !slash(a).utf8.starts(with: slash(b).utf8) && !slash(b).utf8.starts(with: slash(a).utf8)
    }

    /// A local folder by its real path, which is how its listing names what it holds.
    private static func resolved(_ url: URL) -> URL {
        url.isRemote ? url : url.resolvingSymlinksInPath()
    }

    /// Lists both folders with everything below them and compares them. Blocks (disk and network);
    /// cancelling the task it runs in stops it. A folder that can't be read is an error, not an empty folder.
    /// Without `includeHidden`, names starting with a dot are left out on both sides.
    public static func compare(_ leftRoot: URL, _ rightRoot: URL, includeHidden: Bool) throws -> [Entry] {
        try compare(left: try tree(leftRoot), in: leftRoot, right: try tree(rightRoot), in: rightRoot,
                    includeHidden: includeHidden)
    }

    private static func tree(_ root: URL) throws -> [FileItem] {
        // Resolved: a walk doesn't start at a folder that is itself a symlink.
        root.isRemote ? try SFTP.listTree(root) : try Transfers.localTree(resolved(root), strict: true)
    }

    /// The differences between two listings, in path order. A listing holds the entries below its root,
    /// at any depth; folders that exist on both sides are looked into, as far as the listings go.
    /// Throws when a listing names something that is not below its root.
    public static func compare(left: [FileItem], in leftRoot: URL, right: [FileItem], in rightRoot: URL,
                               includeHidden: Bool = true) throws -> [Entry] {
        let leftRoot = resolved(leftRoot), rightRoot = resolved(rightRoot)
        var entries: [Entry] = []
        walk("", leftRoot, rightRoot, try Listing(left, below: leftRoot, includeHidden),
             try Listing(right, below: rightRoot, includeHidden), into: &entries)
        return entries
    }

    private static func walk(_ folder: String, _ leftDir: URL, _ rightDir: URL, _ left: Listing, _ right: Listing,
                             into entries: inout [Entry]) {
        let l = left.children(in: folder), r = right.children(in: folder)
        let names = Set(l.keys).union(r.keys).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for name in names {
            let a = l[name], b = r[name]
            let difference: Difference
            switch (a, b) {
            case (.some, nil): difference = .onlyLeft
            case (nil, .some): difference = .onlyRight
            case let (a?, b?):
                if a.isDirectory && b.isDirectory {
                    walk(folder + name + "/", a.url, b.url, left, right, into: &entries)
                    continue
                }
                guard let found = a.isDirectory != b.isDirectory ? .different : self.difference(a, b) else { continue }
                difference = found
            case (nil, nil): continue
            }
            let path = folder + name
            let contents: [FileItem]
            let leftSize: Int64
            let rightSize: Int64
            if b == nil, let a {
                contents = a.isDirectory ? left.contents(of: path) : []
                leftSize = a.isDirectory ? contents.reduce(0) { $0 + ($1.isDirectory ? 0 : $1.size) } : a.size
                rightSize = 0
            } else if a == nil, let b {
                contents = b.isDirectory ? right.contents(of: path) : []
                leftSize = 0
                rightSize = b.isDirectory ? contents.reduce(0) { $0 + ($1.isDirectory ? 0 : $1.size) } : b.size
            } else {
                contents = []
                leftSize = a.map { left.size(of: $0, at: path) } ?? 0
                rightSize = b.map { right.size(of: $0, at: path) } ?? 0
            }
            entries.append(Entry(path: path, leftURL: a?.url ?? leftDir.child(name),
                                 rightURL: b?.url ?? rightDir.child(name), left: a, right: b, difference: difference,
                                 leftSize: leftSize, rightSize: rightSize, contents: contents))
        }
    }

    /// How two files differ, or nil when they count as the same: equal size and equal date.
    /// A date that is unknown on either side says nothing, so then the size alone decides.
    static func difference(_ a: FileItem, _ b: FileItem) -> Difference? {
        switch dateOrder(a, b) {
        case .orderedDescending: .newerLeft
        case .orderedAscending: .newerRight
        case .orderedSame: a.size == b.size ? nil : .different
        }
    }

    /// Compares modification dates no more precisely than both sides know them: an SFTP listing shows
    /// minutes, or only the day (`isDateOnly`), so with a remote side the dates are cut to that before
    /// they are compared, and a copy never looks newer than its original. Two local files count as
    /// equally old up to two seconds apart: FAT and exFAT volumes keep dates in steps of two seconds.
    static func dateOrder(_ a: FileItem, _ b: FileItem) -> ComparisonResult {
        guard let x = a.modified, let y = b.modified else { return .orderedSame }
        if a.isDateOnly || b.isDateOnly {
            let calendar = Calendar.current
            let dx = calendar.dateInterval(of: .day, for: x)?.start ?? x
            let dy = calendar.dateInterval(of: .day, for: y)?.start ?? y
            return dx.compare(dy)
        }
        if a.url.isRemote || b.url.isRemote {
            let calendar = Calendar.current
            let mx = calendar.dateInterval(of: .minute, for: x)?.start ?? x
            let my = calendar.dateInterval(of: .minute, for: y)?.start ?? y
            return mx.compare(my)
        }
        return abs(x.timeIntervalSince(y)) <= 2 ? .orderedSame : x.compare(y)
    }

    /// One side's listing, by folder. Folders are named by their path below the root ("", "sub/",
    /// "sub/deep/"), not by their URL: a root can be reached by more than one path.
    private struct Listing {
        private let byFolder: [String: [FileItem]]
        private let includeHidden: Bool

        init(_ items: [FileItem], below root: URL, _ includeHidden: Bool) throws {
            self.includeHidden = includeHidden
            let base = Transfers.path(root), prefix = base.hasSuffix("/") ? base : base + "/"
            var grouped: [String: [FileItem]] = [:]
            for item in items.lazy.filter({ !$0.isParentLink }).map(\.unfollowed) {
                let path = Transfers.path(item.url)
                // By byte, as the file system reads a path: "/" and a combining mark after it are one Character.
                guard path.utf8.starts(with: prefix.utf8) else {
                    throw SFTPError(message: "Cannot compare: \(item.url.displayPath) is not in \(root.displayPath).")
                }
                var rel = path[path.utf8.index(path.startIndex, offsetBy: prefix.utf8.count)...]
                while rel.last == "/" { rel = rel.dropLast() }
                let folder: String
                if let slash = rel.utf8.lastIndex(of: 0x2F) {
                    folder = String(rel[..<rel.utf8.index(after: slash)])
                } else {
                    folder = ""
                }
                grouped[folder, default: []].append(item)
            }
            byFolder = grouped
        }

        func children(in folder: String) -> [String: FileItem] {
            guard let listed = byFolder[folder] else { return [:] }
            var map: [String: FileItem] = [:]
            map.reserveCapacity(listed.count)
            for item in listed where includeHidden || !item.name.hasPrefix(".") {
                if map[item.name] == nil { map[item.name] = item }
            }
            return map
        }

        /// Everything below the folder at `path`, hidden names included.
        func contents(of path: String) -> [FileItem] {
            var result: [FileItem] = []
            collectContents(of: path, into: &result)
            return result
        }

        private func collectContents(of path: String, into result: inout [FileItem]) {
            guard let children = byFolder[path + "/"] else { return }
            result.reserveCapacity(result.count + children.count)
            for child in children {
                result.append(child)
                if child.isDirectory { collectContents(of: path + "/" + child.name, into: &result) }
            }
        }

        func size(of item: FileItem, at path: String) -> Int64 {
            item.isDirectory ? directorySize(at: path) : item.size
        }

        private func directorySize(at path: String) -> Int64 {
            guard let children = byFolder[path + "/"] else { return 0 }
            var total: Int64 = 0
            for child in children {
                total += child.isDirectory ? directorySize(at: path + "/" + child.name) : child.size
            }
            return total
        }
    }

    // MARK: - Synchronizing

    /// What a synchronization will do. Nothing else is touched.
    public struct Plan: Sendable {
        public struct Copy: Sendable {
            public let source: FileItem
            public let target: URL
            /// The file at the target that the copy replaces, as it was when the folders were compared.
            public let existing: FileItem?
        }

        /// An entry to remove, as it was when the folders were compared: for a folder, with all it held.
        public struct Delete: Sendable {
            public let item: FileItem
            public let contents: [FileItem]
        }

        public var copies: [Copy] = []
        public var deletes: [Delete] = []

        public var isEmpty: Bool { copies.isEmpty && deletes.isEmpty }
    }

    /// The copies and deletes that `actions` (one per entry) ask for. An action its entry doesn't allow
    /// counts as skip.
    public static func plan(_ entries: [Entry], actions: [Action]) -> Plan {
        var plan = Plan()
        for (entry, action) in zip(entries, actions) where entry.allows(action) {
            switch action {
            case .copyToRight:
                plan.copies.append(.init(source: entry.left!, target: entry.rightURL, existing: entry.right))
            case .copyToLeft:
                plan.copies.append(.init(source: entry.right!, target: entry.leftURL, existing: entry.left))
            case .delete:
                plan.deletes.append(.init(item: entry.left ?? entry.right!, contents: entry.contents))
            case .skip:
                break
            }
        }
        return plan
    }

    /// Carries out `plan` as one transfer: the copies first, then the deletes (local ones go to the
    /// Trash, remote ones are permanent). A cancel stops it before anything is deleted.
    /// What is at a target, or is to be deleted, must still be what the comparison saw: a file that
    /// changed or appeared since is left alone and reported. So is a remote file modified within about
    /// two minutes of `compared`, when the folders were listed: its listed date would not show a later
    /// change (`Transfers.changesShow`). Blocks; returns what went wrong.
    public static func perform(_ plan: Plan, compared: Date,
                               progress: TransferProgress = TransferProgress()) -> [TransferError] {
        var errors: [TransferError] = []
        let copies = plan.copies.filter { copy in
            guard let existing = copy.existing, !Transfers.changesShow(in: existing, listed: compared) else { return true }
            errors.append(kept(existing.url, tooFresh))
            return false
        }
        let choices = Dictionary(copies.compactMap { copy in
            copy.existing.map { (copy.target, ConflictChoice(policy: .overwrite, existing: $0)) }
        }, uniquingKeysWith: { first, _ in first })
        errors += Transfers.transfer(.copy, plan: copies.map { ($0.source.url, $0.target) }, policy: .skip,
                                     choices: choices, progress: progress)
        for delete in plan.deletes {
            do {
                try progress.waitWhilePaused()
                try remove(delete, compared: compared, errors: &errors)
            } catch is TransferCancelled {
                break
            } catch {
                errors.append(TransferError(source: delete.item.url, message: error.localizedDescription))
            }
        }
        return errors
    }

    private static let tooFresh = "was modified too recently to tell whether it changed after the comparison"

    private static func kept(_ url: URL, _ why: String) -> TransferError {
        TransferError(source: url, message: "\(url.displayPath) \(why), kept.")
    }

    /// Why `now` must not be removed as `seen`, the entry the comparison listed; nil when it still is
    /// that entry. A folder only has to be a folder still: what it holds is checked file by file.
    private static func objection(to now: FileItem, seen: FileItem, compared: Date) -> String? {
        if now.isDirectory != seen.isDirectory || now.isSymlink != seen.isSymlink
            || (!seen.isDirectory && (now.size != seen.size || now.modified != seen.modified)) {
            return "changed after the comparison"
        }
        return seen.isDirectory || Transfers.changesShow(in: seen, listed: compared) ? nil : tooFresh
    }

    /// Removes an entry that exists on one side only, as far as it still is what the comparison listed.
    /// Of a folder, the files that are as they were listed go, and then the folders that are empty: a
    /// file that was added or changed since stays, with the folders around it, and is reported.
    private static func remove(_ delete: Plan.Delete, compared: Date, errors: inout [TransferError]) throws {
        let seen = delete.item
        guard let now = try Transfers.item(at: seen.url) else {
            errors.append(TransferError(source: seen.url, message: "\(seen.url.displayPath) no longer exists, skipped."))
            return
        }
        if let problem = objection(to: now, seen: seen, compared: compared) {
            errors.append(kept(seen.url, problem))
            return
        }
        guard seen.isDirectory else {
            errors += Transfers.delete([seen.url])
            return
        }

        let listed = Dictionary(delete.contents.map { (Transfers.path($0.url), $0) }, uniquingKeysWith: { first, _ in first })
        var files: [URL] = [], folders = [seen.url], complete = true
        for item in try tree(seen.url) { // parents come before what they hold
            let problem = listed[Transfers.path(item.url)].map { objection(to: item, seen: $0, compared: compared) }
                ?? "appeared after the comparison"
            if let problem {
                errors.append(kept(item.url, problem))
                complete = false
            } else if item.isDirectory {
                folders.append(item.url)
            } else {
                files.append(item.url)
            }
        }
        if seen.url.isRemote {
            // "-": a folder that still holds something stays. With nothing kept, one that stays is an error.
            let rmdir = complete ? "rmdir" : "-rmdir"
            try SFTP.run(seen.url.host!, files.map { "rm \(try SFTP.quote($0.remotePath))" }
                + folders.reversed().map { "\(rmdir) \(try SFTP.quote($0.remotePath))" })
        } else if complete {
            errors += Transfers.delete([seen.url]) // to the Trash in one piece
        } else {
            errors += FileOperations.trash(files)
            for folder in folders.reversed() { rmdir(folder.path) } // fails, as it should, when not empty
        }
    }
}
