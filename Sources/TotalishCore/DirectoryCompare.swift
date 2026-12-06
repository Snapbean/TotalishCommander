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

    /// Lists both folders with everything below them and compares them. Blocks (disk and network).
    /// Without `includeHidden`, names starting with a dot are left out on both sides.
    public static func compare(_ leftRoot: URL, _ rightRoot: URL, includeHidden: Bool) throws -> [Entry] {
        compare(left: try tree(leftRoot), in: leftRoot, right: try tree(rightRoot), in: rightRoot,
                includeHidden: includeHidden)
    }

    private static func tree(_ root: URL) throws -> [FileItem] {
        root.isRemote ? try SFTP.listTree(root) : try Transfers.localTree(root)
    }

    /// The differences between two listings, in path order. A listing holds the entries below its root,
    /// at any depth; folders that exist on both sides are looked into, as far as the listings go.
    public static func compare(left: [FileItem], in leftRoot: URL, right: [FileItem], in rightRoot: URL,
                               includeHidden: Bool = true) -> [Entry] {
        var entries: [Entry] = []
        walk("", leftRoot, rightRoot, Listing(left, includeHidden), Listing(right, includeHidden), into: &entries)
        return entries
    }

    private static func walk(_ folder: String, _ leftDir: URL, _ rightDir: URL, _ left: Listing, _ right: Listing,
                             into entries: inout [Entry]) {
        let l = left.children(of: leftDir), r = right.children(of: rightDir)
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
            entries.append(Entry(path: folder + name, leftURL: a?.url ?? leftDir.child(name),
                                 rightURL: b?.url ?? rightDir.child(name), left: a, right: b, difference: difference,
                                 leftSize: a.map(left.size) ?? 0, rightSize: b.map(right.size) ?? 0))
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
    /// they are compared, and a copy never looks newer than its original. Two local files are compared
    /// to the second.
    static func dateOrder(_ a: FileItem, _ b: FileItem) -> ComparisonResult {
        guard let x = a.modified, let y = b.modified else { return .orderedSame }
        let unit: Calendar.Component = a.isDateOnly || b.isDateOnly ? .day
            : a.url.isRemote || b.url.isRemote ? .minute : .second
        let calendar = Calendar.current
        func cut(_ date: Date) -> Date { calendar.dateInterval(of: unit, for: date)?.start ?? date }
        return cut(x).compare(cut(y))
    }

    /// One side's listing, by folder.
    private struct Listing {
        private let byParent: [String: [FileItem]]

        init(_ items: [FileItem], _ includeHidden: Bool) {
            let listed = items.filter { !$0.isParentLink && (includeHidden || !$0.name.hasPrefix(".")) }
            byParent = Dictionary(grouping: listed) { Transfers.path($0.url.parentDirectory ?? $0.url) }
        }

        func children(of url: URL) -> [String: FileItem] {
            Dictionary((byParent[Transfers.path(url)] ?? []).map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        }

        func size(of item: FileItem) -> Int64 {
            item.isDirectory ? children(of: item.url).values.reduce(0) { $0 + size(of: $1) } : item.size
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

        public var copies: [Copy] = []
        /// Entries to remove, as they were when the folders were compared.
        public var deletes: [FileItem] = []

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
                plan.deletes.append(entry.left ?? entry.right!)
            case .skip:
                break
            }
        }
        return plan
    }

    /// Carries out `plan` as one transfer: the copies first, then the deletes (local ones go to the
    /// Trash, remote ones are permanent). A cancel stops it before anything is deleted.
    /// What is at a target, or is to be deleted, must still be what the comparison saw: a file that
    /// changed or appeared since is left alone and reported. Blocks; returns what went wrong.
    public static func perform(_ plan: Plan, progress: TransferProgress = TransferProgress()) -> [TransferError] {
        let choices = Dictionary(plan.copies.compactMap { copy in
            copy.existing.map { (copy.target, ConflictChoice(policy: .overwrite, existing: $0)) }
        }, uniquingKeysWith: { first, _ in first })
        var errors = Transfers.transfer(.copy, plan: plan.copies.map { ($0.source.url, $0.target) }, policy: .skip,
                                        choices: choices, progress: progress)
        for seen in plan.deletes {
            do {
                try progress.waitWhilePaused()
                let now = try Transfers.item(at: seen.url)
                guard let now, now.size == seen.size, now.modified == seen.modified,
                      now.isDirectory == seen.isDirectory else {
                    let problem = now == nil ? "no longer exists" : "changed after you chose to delete it"
                    errors.append(TransferError(source: seen.url, message: "\(seen.url.displayPath) \(problem), skipped."))
                    continue
                }
                errors += Transfers.delete([seen.url])
            } catch is TransferCancelled {
                break
            } catch {
                errors.append(TransferError(source: seen.url, message: error.localizedDescription))
            }
        }
        return errors
    }
}
