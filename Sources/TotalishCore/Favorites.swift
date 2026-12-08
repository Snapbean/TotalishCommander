import Foundation

/// The directory hotlist: bookmarked folders in the order they were added.
/// Paths are display paths ("/Users/mira" or "workserver:/home/mira").
public struct Favorites: Sendable, Equatable {
    public private(set) var paths: [String] = []

    public init() {}

    /// Reads the plain-text form: one folder per line. Empty lines, lines starting with "#"
    /// and folders listed a second time are ignored.
    public init(text: String) {
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            add(line.trimmingCharacters(in: .whitespaces))
        }
    }

    /// The plain-text form read by `init(text:)`.
    public var text: String {
        (Self.header + paths).joined(separator: "\n") + "\n"
    }

    private static let header = [
        "# Favorite folders of TotalishCommander, in the order of the favorites menu.",
        "# One folder per line, a path or host:/path. Edit, reorder or delete lines freely.",
    ]

    public func contains(_ path: String) -> Bool { paths.contains(path) }

    /// Adds `path` at the end; a folder that is already a favorite keeps its place.
    public mutating func add(_ path: String) {
        if !path.isEmpty, !contains(path) { paths.append(path) }
    }

    public mutating func remove(_ path: String) {
        paths.removeAll { $0 == path }
    }
}
