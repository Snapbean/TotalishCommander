import Foundation

/// File name patterns for marking and filtering: `*` stands for any run of characters (also none),
/// `?` for exactly one; case is ignored. Several patterns are separated by `;` and a name matches
/// when any of them does. Spaces belong to the pattern, so names with spaces need no quoting.
public struct NamePattern: Sendable {
    private let globs: [[Character]]

    /// With `containing`, a pattern without wildcards matches anywhere in the name: `rep` works like `*rep*`.
    public init(_ text: String, containing: Bool = false) {
        globs = text.split(separator: ";").compactMap { part in
            let glob = part.trimmingCharacters(in: .whitespaces).lowercased()
            guard !glob.isEmpty else { return nil }
            let hasWildcard = glob.contains("*") || glob.contains("?")
            return Array(containing && !hasWildcard ? "*\(glob)*" : glob)
        }
    }

    /// No pattern at all (empty input): matches nothing.
    public var isEmpty: Bool { globs.isEmpty }

    /// The patterns one by one, lowercased, with `*` and `?` as their only wildcards.
    var patterns: [String] { globs.map { String($0) } }

    public func matches(_ name: String) -> Bool {
        let name = Array(name.lowercased())
        return globs.contains { Self.match($0, name) }
    }

    /// The ".." entry never matches: it can't be marked and is never filtered by name.
    public func matches(_ item: FileItem) -> Bool {
        !item.isParentLink && matches(item.name)
    }

    private static func match(_ glob: [Character], _ name: [Character]) -> Bool {
        var g = 0, n = 0
        // Where to resume when the text after the last `*` stops matching: let that `*` take one more character.
        var star = -1, starName = 0
        while n < name.count {
            if g < glob.count, glob[g] == "*" {
                star = g
                starName = n
                g += 1
            } else if g < glob.count, glob[g] == "?" || glob[g] == name[n] {
                g += 1
                n += 1
            } else if star >= 0 {
                g = star + 1
                starName += 1
                n = starName
            } else {
                return false
            }
        }
        return glob[g...].allSatisfy { $0 == "*" }
    }
}
