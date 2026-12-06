import Foundation

/// Folders ranked by how often and how recently they were visited, after zoxide.
/// Paths are display paths ("/Users/mira" or "workserver:/home/mira").
public struct VisitHistory: Sendable {
    struct Entry: Sendable {
        var rank: Double
        var last: Date

        /// Recent visits weigh more: ×4 within the hour, ×2 within the day, ÷2 within the week, ÷4 after.
        func score(at now: Date) -> Double {
            switch now.timeIntervalSince(last) {
            case ..<3600: rank * 4
            case ..<86400: rank * 2
            case ..<604_800: rank / 2
            default: rank / 4
            }
        }
    }

    /// Once the ranks add up to more than this, all are scaled down and folders falling below 1 are forgotten.
    static let maxTotalRank = 10000.0

    private(set) var entries: [String: Entry] = [:]

    public init() {}

    /// Reads the plain-text form: one folder per line as "rank, last visit (ISO 8601), path",
    /// separated by whitespace. Lines starting with "#" and lines that do not parse are ignored.
    public init(text: String) {
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let fields = line.split(maxSplits: 2, whereSeparator: \.isWhitespace)
            guard fields.count == 3, let rank = Double(fields[0]), rank > 0,
                  let last = try? Date(String(fields[1]), strategy: .iso8601) else { continue }
            let path = fields[2].trimmingCharacters(in: .whitespaces)
            if !path.isEmpty { entries[path] = Entry(rank: rank, last: last) }
        }
    }

    /// The plain-text form read by `init(text:)`, most visited first.
    public var text: String {
        let lines = entries
            .sorted { $0.value.rank != $1.value.rank ? $0.value.rank > $1.value.rank : $0.key < $1.key }
            .map { "\(String(format: "%g", $0.value.rank))\t\($0.value.last.formatted(.iso8601))\t\($0.key)" }
        return (Self.header + lines).joined(separator: "\n") + "\n"
    }

    private static let header = [
        "# Folders visited in TotalishCommander, ranked for Go to Folder.",
        "# One folder per line: visits, last visit (UTC), path. Edit or delete lines freely;",
        "# more visits and a more recent last visit rank a folder higher.",
    ]

    public mutating func add(_ path: String, now: Date = Date()) {
        entries[path, default: Entry(rank: 0, last: now)].rank += 1
        entries[path]!.last = now

        let total = entries.values.reduce(0) { $0 + $1.rank }
        guard total > Self.maxTotalRank else { return }
        let factor = 0.9 * Self.maxTotalRank / total
        entries = entries.compactMapValues { entry in
            let rank = entry.rank * factor
            return rank < 1 ? nil : Entry(rank: rank, last: entry.last)
        }
    }

    public mutating func remove(_ path: String) {
        entries[path] = nil
    }

    /// Visited paths matching `query`, best first. An empty query matches everything.
    public func matches(_ query: String, now: Date = Date()) -> [String] {
        let keywords = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        return entries
            .filter { Self.matches($0.key, keywords: keywords) }
            .map { (path: $0.key, score: $0.value.score(at: now)) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.path < $1.path }
            .map(\.path)
    }

    /// zoxide's rules, ignoring case: the keywords occur in the path in order,
    /// and the last keyword (its part after any "/") hits the last path component.
    static func matches(_ path: String, keywords: [String]) -> Bool {
        guard let lastKeyword = keywords.last else { return true }
        let path = path.lowercased()
        var rest = path[...]
        for keyword in keywords {
            guard let range = rest.range(of: keyword) else { return false }
            rest = rest[range.upperBound...]
        }
        guard let tail = lastKeyword.split(separator: "/").last else { return true }
        return (path.split(separator: "/").last ?? path[...]).contains(tail)
    }
}
