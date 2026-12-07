import Foundation

/// What is remembered of a tab between launches.
public struct SavedTab: Codable, Equatable, Sendable {
    /// The folder on this Mac.
    public var path: String
    /// A `FileSortOrder.storageValue`.
    public var sort: String
    public var locked: Bool

    public init(path: String, sort: FileSortOrder = .default, locked: Bool = false) {
        self.path = path
        self.sort = sort.storageValue
        self.locked = locked
    }

    public var sortOrder: FileSortOrder { FileSortOrder(storageValue: sort) ?? .default }
}

/// The tabs of one panel as they are kept in the preferences: at least one, and which of them is shown.
public struct SavedTabs: Codable, Equatable, Sendable {
    public private(set) var tabs: [SavedTab]
    public private(set) var active: Int

    /// What to remember of a panel's open tabs. Only folders on this Mac are restored at launch: a tab on
    /// a remote machine is left out, and one inside an archive counts as the folder the archive is in.
    /// When the shown tab is left out, the nearest one before it takes its place. Nil when no tab is local.
    public init?(open: [(directory: URL, sort: FileSortOrder, locked: Bool)], active: Int) {
        let kept = open.map { !$0.directory.isRemote }
        self.init(tabs: open.map { SavedTab(path: $0.directory.diskFolder.path, sort: $0.sort, locked: $0.locked) },
                  active: active, keeping: kept)
    }

    /// The tabs to open at launch: the stored ones (a `storageValue`) whose folders still exist. Without
    /// stored tabs, as after an update from a version that had none, the panel's single folder and sort
    /// order of then (`legacyPath`, `legacySort`) become its one tab; `fallback` is the folder to show
    /// when nothing else is left.
    public init(storageValue: String?, legacyPath: String?, legacySort: String?, fallback: String,
                exists: (String) -> Bool) {
        if let stored = storageValue.flatMap({ try? JSONDecoder().decode(SavedTabs.self, from: Data($0.utf8)) }),
           !stored.tabs.isEmpty {
            self = SavedTabs(tabs: stored.tabs, active: stored.active, keeping: stored.tabs.map { exists($0.path) })
                ?? SavedTabs(tabs: [SavedTab(path: fallback)], active: 0, keeping: [true])!
        } else {
            let sort = legacySort.flatMap(FileSortOrder.init(storageValue:)) ?? .default
            let path = legacyPath.flatMap { exists($0) ? $0 : nil } ?? fallback
            tabs = [SavedTab(path: path, sort: sort)]
            active = 0
        }
    }

    /// The tabs marked in `keeping`; the shown one is `active` or, if that goes, the nearest kept one before it.
    private init?(tabs: [SavedTab], active: Int, keeping: [Bool]) {
        self.tabs = zip(tabs, keeping).filter(\.1).map(\.0)
        guard !self.tabs.isEmpty else { return nil }
        let before = keeping.prefix(max(0, active)).filter { $0 }.count
        let stays = keeping.indices.contains(active) && keeping[active]
        self.active = min(stays ? before : max(0, before - 1), self.tabs.count - 1)
    }

    /// Compact form for persisting: JSON, so any path survives.
    public var storageValue: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: (try? encoder.encode(self)) ?? Data(), as: UTF8.self)
    }
}

public enum TabRules {
    /// A locked tab stays in its folder: going anywhere else from it opens a new tab. Listing the same
    /// folder again (a refresh, or the same path written differently) does not.
    public static func opensNewTab(locked: Bool, from: URL, to: URL) -> Bool {
        locked && place(from) != place(to)
    }

    /// A folder as text that is equal exactly for the same folder: machine, archive depth and tidied path.
    private static func place(_ url: URL) -> String {
        let path = url.isFileURL ? url.standardizedFileURL.path : Location.normalize(url.path)
        return "\(url.scheme ?? "")|\(url.host ?? "")|\(url.query ?? "")|\(path)"
    }
}
