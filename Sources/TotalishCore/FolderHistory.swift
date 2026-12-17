import Foundation

/// The folders a tab went through, oldest first, and which of them it shows now: what Back and Forward
/// step through. Any location counts: a folder on this Mac or a remote machine, the inside of an archive,
/// search results.
public struct FolderHistory: Sendable {
    public struct Entry: Equatable, Sendable {
        public let location: URL
        /// The entry the cursor was on when the folder was left, by the name shown; nil until then.
        public var cursor: String?
        /// For search results, the files that were fed: two searches of one folder share a location.
        public let files: [URL]?

        public init(location: URL, cursor: String? = nil, files: [URL]? = nil) {
            self.location = location
            self.cursor = cursor
            self.files = files
        }

        /// The same thing to show: the same location and, for search results, the same files.
        func shows(_ location: URL, _ files: [URL]?) -> Bool { self.location == location && self.files == files }
    }

    /// More folders than this are not kept: the oldest go.
    public static let limit = 50

    public private(set) var entries: [Entry] = []
    /// The entry that is shown; 0 while there is none.
    public private(set) var index = 0

    public init() {}

    public var canGoBack: Bool { index > 0 }
    public var canGoForward: Bool { index < entries.count - 1 }

    /// The entry `delta` steps (-1 is back, 1 forward) from the shown one, or from the entry at `position`
    /// when a step there is still under way; nil beyond either end.
    public func index(stepping delta: Int, from position: Int? = nil) -> Int? {
        let target = (position ?? index) + delta
        return entries.indices.contains(target) ? target : nil
    }

    /// The tab arrived at `location` by going there, not by stepping through the history: it becomes the
    /// newest entry, and what lay ahead of the folder that was left is forgotten. `cursor` is where the
    /// cursor was in that folder; `files` are those of search results. Arriving at what the tab already
    /// shows changes nothing; other results of a search of the same folder are a new entry.
    public mutating func visit(_ location: URL, files: [URL]? = nil, leaving cursor: String?) {
        guard !entries.isEmpty else { return entries = [Entry(location: location, files: files)] }
        guard !entries[index].shows(location, files) else { return }
        entries[index].cursor = cursor
        entries.removeSubrange((index + 1)...)
        entries.append(Entry(location: location, files: files))
        entries.removeFirst(max(0, entries.count - Self.limit))
        index = entries.count - 1
    }

    /// The tab arrived at the entry at `target` by stepping there; `cursor` is where the cursor was in
    /// the folder that was left.
    public mutating func move(to target: Int, leaving cursor: String?) {
        guard entries.indices.contains(target), target != index else { return }
        entries[index].cursor = cursor
        index = target
    }

    /// Forgets the entry at `target`, a folder that is gone. The shown entry stays. Where that leaves
    /// the same folder twice in a row, the two become one, so that a step always leads somewhere else.
    public mutating func remove(at target: Int) {
        guard entries.indices.contains(target), target != index else { return }
        entries.remove(at: target)
        if target < index { index -= 1 }
        guard target > 0, target < entries.count,
              entries[target - 1].shows(entries[target].location, entries[target].files) else { return }
        // Of the two the later one stays, with the newer cursor, unless the earlier one is shown.
        let dropped = target - 1 == index ? target : target - 1
        entries.remove(at: dropped)
        if dropped < index { index -= 1 }
    }
}
