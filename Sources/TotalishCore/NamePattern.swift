import Foundation

/// File name patterns for marking and filtering: `*` stands for any run of characters (also none),
/// `?` for exactly one; case is ignored. Several patterns are separated by `;` and a name matches
/// when any of them does. Spaces belong to the pattern, so names with spaces need no quoting.
public struct NamePattern: Sendable {
    private enum ASCIIKind: Sendable {
        case any
        case exact([UInt8])
        case prefix([UInt8])
        case suffix([UInt8])
        case contains([UInt8])
        case glob([UInt8])
    }

    private struct Compiled: Sendable {
        let chars: [Character]
        let ascii: ASCIIKind?
    }

    private let globs: [Compiled]
    private let allASCII: Bool

    /// With `containing`, a pattern without wildcards matches anywhere in the name: `rep` works like `*rep*`.
    public init(_ text: String, containing: Bool = false) {
        let compiled: [Compiled] = text.split(separator: ";").compactMap { part in
            let glob = part.trimmingCharacters(in: .whitespaces).lowercased()
            guard !glob.isEmpty else { return nil }
            let hasWildcard = glob.contains("*") || glob.contains("?")
            let full = containing && !hasWildcard ? "*\(glob)*" : glob
            let ascii: ASCIIKind? = Self.compileASCII(full)
            return Compiled(chars: Array(full), ascii: ascii)
        }
        globs = compiled
        allASCII = compiled.allSatisfy { $0.ascii != nil }
    }

    /// No pattern at all (empty input): matches nothing.
    public var isEmpty: Bool { globs.isEmpty }

    /// The patterns one by one, lowercased, with `*` and `?` as their only wildcards.
    var patterns: [String] { globs.map { String($0.chars) } }

    public func matches(_ name: String) -> Bool {
        guard !globs.isEmpty else { return false }
        if allASCII {
            if let matched = matchIfASCII(name) { return matched }
        }
        let chars = Array(name.lowercased())
        return globs.contains { Self.match($0.chars, chars) }
    }

    private func matchIfASCII(_ name: String) -> Bool? {
        if let result: Bool? = name.utf8.withContiguousStorageIfAvailable({ buf in
            for i in 0..<buf.count {
                let b = buf[i]
                if b < 0x20 || b >= 0x80 { return nil }
            }
            for glob in globs {
                if let ascii = glob.ascii, Self.matchASCII(ascii, buf) { return true }
            }
            return false
        }) {
            return result
        }
        // Fallback for bridged NSString inputs (non-contiguous UTF-8).
        var copy = name
        return copy.withUTF8 { buf in
            for i in 0..<buf.count {
                let b = buf[i]
                if b < 0x20 || b >= 0x80 { return nil }
            }
            for glob in globs {
                if let ascii = glob.ascii, Self.matchASCII(ascii, buf) { return true }
            }
            return false
        }
    }

    /// The ".." entry never matches: it can't be marked and is never filtered by name.
    public func matches(_ item: FileItem) -> Bool {
        !item.isParentLink && matches(item.name)
    }

    private static func compileASCII(_ full: String) -> ASCIIKind? {
        let bytes = Array(full.utf8)
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x80 }) else { return nil }
        let star: UInt8 = 0x2A, qmark: UInt8 = 0x3F
        if bytes.allSatisfy({ $0 == star }) { return .any }
        if !bytes.contains(qmark) {
            let starCount = bytes.reduce(0) { $0 + ($1 == star ? 1 : 0) }
            if starCount == 0 { return .exact(bytes) }
            if starCount == 1 {
                if bytes.first == star { return .suffix(Array(bytes.dropFirst())) }
                if bytes.last == star { return .prefix(Array(bytes.dropLast())) }
            }
            if starCount == 2, bytes.first == star, bytes.last == star {
                return .contains(Array(bytes[1..<(bytes.count - 1)]))
            }
        }
        return .glob(bytes)
    }

    @inline(__always)
    private static func foldASCII(_ b: UInt8) -> UInt8 {
        (b >= 0x41 && b <= 0x5A) ? (b &+ 32) : b
    }

    private static func matchASCII(_ pattern: ASCIIKind, _ name: UnsafeBufferPointer<UInt8>) -> Bool {
        let nCount = name.count
        switch pattern {
        case .any:
            return true
        case .exact(let needle):
            guard nCount == needle.count else { return false }
            for i in 0..<nCount {
                if foldASCII(name[i]) != needle[i] { return false }
            }
            return true
        case .prefix(let needle):
            let pCount = needle.count
            guard nCount >= pCount else { return false }
            for i in 0..<pCount {
                if foldASCII(name[i]) != needle[i] { return false }
            }
            return true
        case .suffix(let needle):
            let sCount = needle.count
            guard nCount >= sCount else { return false }
            let offset = nCount - sCount
            for i in 0..<sCount {
                if foldASCII(name[offset + i]) != needle[i] { return false }
            }
            return true
        case .contains(let needle):
            let m = needle.count
            guard m > 0 else { return true }
            guard nCount >= m else { return false }
            let first = needle[0]
            let limit = nCount - m
            var i = 0
            while i <= limit {
                if foldASCII(name[i]) == first {
                    var j = 1
                    while j < m, foldASCII(name[i + j]) == needle[j] { j += 1 }
                    if j == m { return true }
                }
                i += 1
            }
            return false
        case .glob(let glob):
            let gCount = glob.count
            var g = 0, n = 0, star = -1, starName = 0
            while n < nCount {
                if g < gCount, glob[g] == 0x2A {
                    star = g
                    starName = n
                    g += 1
                } else if g < gCount, glob[g] == 0x3F || glob[g] == foldASCII(name[n]) {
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
            while g < gCount, glob[g] == 0x2A { g += 1 }
            return g == gCount
        }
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
