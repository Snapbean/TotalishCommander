import Foundation

/// How the multi-rename tool builds a new name: the pattern first, then search & replace, then the case change.
public struct RenameRule: Equatable, Sendable {
    public enum LetterCase: Sendable, CaseIterable {
        case unchanged, lower, upper, title
    }

    /// `[N]` name without extension, `[E]` extension, `[C]` counter, `[D]` modification date (yyyy-MM-dd).
    /// Anything else is taken literally.
    public var pattern = "[N].[E]"
    public var counterStart = 1
    public var counterStep = 1
    /// The counter is padded with zeros to this many digits (1–9).
    public var counterDigits = 1
    /// Empty: nothing is replaced.
    public var search = ""
    public var replacement = ""
    /// `search` is a regular expression; `replacement` may then refer to groups as `$1`.
    public var isRegex = false
    /// Lower and upper change the whole name; title capitalises the words of the name and leaves the extension alone.
    public var letterCase = LetterCase.unchanged

    public init() {}
}

/// One file getting a new name within its folder.
public struct Rename: Equatable, Sendable {
    public let from: String
    public let to: String

    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }
}

/// Renames several files of one folder at once. Planning is pure; only `perform` touches the file system.
public enum MultiRename {
    /// Why a rename cannot be carried out.
    public enum Problem: Sendable {
        case invalid, duplicate, exists

        public var text: String {
            switch self {
            case .invalid: "not a valid name"
            case .duplicate: "duplicate name"
            case .exists: "already exists"
            }
        }
    }

    /// The new name of each item, in the same order. The counter follows that order.
    /// Throws when `rule.search` is not a valid regular expression.
    public static func names(for items: [FileItem], rule: RenameRule) throws -> [String] {
        var regex: NSRegularExpression?
        if rule.isRegex && !rule.search.isEmpty {
            do {
                regex = try NSRegularExpression(pattern: rule.search)
            } catch {
                throw SFTPError(message: "\"\(rule.search)\" is not a valid regular expression.")
            }
        }
        let dates = DateFormatter()
        dates.locale = Locale(identifier: "en_US_POSIX")
        dates.dateFormat = "yyyy-MM-dd"

        return items.enumerated().map { index, item in
            let counter = rule.counterStart &+ index &* rule.counterStep
            var name = expand(rule.pattern, for: item, counter: pad(counter, digits: rule.counterDigits),
                              date: item.modified.map(dates.string(from:)) ?? "")
            if let regex {
                name = regex.stringByReplacingMatches(in: name, range: NSRange(name.startIndex..., in: name),
                                                      withTemplate: rule.replacement)
            } else if !rule.search.isEmpty {
                name = name.replacingOccurrences(of: rule.search, with: rule.replacement)
            }
            switch rule.letterCase {
            case .unchanged: break
            case .lower: name = name.lowercased()
            case .upper: name = name.uppercased()
            case .title:
                // Same split as FileItem: folders and dotfiles like ".zshrc" have no extension.
                let ext = item.isDirectory ? "" : (name as NSString).pathExtension
                if ext.isEmpty || name.count <= ext.count + 1 {
                    name = name.capitalized
                } else {
                    name = name.dropLast(ext.count + 1).capitalized + "." + ext
                }
            }
            return name
        }
    }

    private static func expand(_ pattern: String, for item: FileItem, counter: String, date: String) -> String {
        var result = ""
        var index = pattern.startIndex
        while index < pattern.endIndex {
            let rest = pattern[index...]
            if rest.hasPrefix("[N]") {
                result += item.baseName
            } else if rest.hasPrefix("[E]") {
                // "[N].[E]" must not leave a trailing dot on names without an extension.
                if item.fileExtension.isEmpty && result.hasSuffix(".") { result.removeLast() }
                result += item.fileExtension
            } else if rest.hasPrefix("[C]") {
                result += counter
            } else if rest.hasPrefix("[D]") {
                result += date
            } else {
                result.append(pattern[index])
                index = pattern.index(after: index)
                continue
            }
            index = pattern.index(index, offsetBy: 3)
        }
        return result
    }

    private static func pad(_ value: Int, digits: Int) -> String {
        let number = String(value.magnitude)
        let zeros = String(repeating: "0", count: max(0, min(max(digits, 1), 9) - number.count))
        return (value < 0 ? "-" : "") + zeros + number
    }

    /// Names are compared the way the least strict file system would: ignoring case and Unicode composition.
    /// That is right for macOS and Windows, and on Linux merely refuses a few renames that would have worked.
    private static func key(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// What stops each rename, if anything, in the same order. `existing` holds every name in the folder,
    /// including the files being renamed. Names that swap or shift (a → b, b → c) are not conflicts.
    public static func problems(in renames: [Rename], existing: [String]) -> [Problem?] {
        let changes = renames.filter { $0.from != $0.to }
        // What stays in the folder: every name except the old names of the files that get a new one.
        var occupied: [String: Int] = [:]
        for name in existing { occupied[key(name), default: 0] += 1 }
        for change in changes { occupied[key(change.from), default: 0] -= 1 }
        var targets: [String: Int] = [:]
        for change in changes { targets[key(change.to), default: 0] += 1 }

        return renames.map { rename in
            let name = rename.to
            if name == rename.from { return nil }
            if name.isEmpty || name == "." || name == ".." || name.contains("/") || name.contains("\0") { return .invalid }
            if targets[key(name), default: 0] > 1 { return .duplicate }
            if occupied[key(name), default: 0] > 0 { return .exists }
            return nil
        }
    }

    /// The single renames to run, in an order in which no step meets an existing file. A file whose new name
    /// is still the old name of another one takes a detour over a temporary name, which resolves swaps and chains.
    static func steps(for renames: [Rename], existing: [String]) -> [Rename] {
        let changes = renames.filter { $0.from != $0.to }
        let sources = Set(changes.map { key($0.from) })
        var taken = Set((existing + changes.map(\.to)).map(key))
        var aside: [Rename] = [], direct: [Rename] = [], back: [Rename] = []
        for change in changes {
            // A name that only changes its case is its own old name: no detour.
            guard sources.contains(key(change.to)), key(change.to) != key(change.from) else {
                direct.append(change)
                continue
            }
            var number = 0, temporary = ""
            repeat {
                number += 1
                temporary = ".tc-rename-\(number)"
            } while !taken.insert(key(temporary)).inserted
            aside.append(Rename(from: change.from, to: temporary))
            back.append(Rename(from: temporary, to: change.to))
        }
        return aside + direct + back
    }

    /// Renames inside `directory` (local or remote). The folder is listed again first, hidden files included,
    /// and nothing is renamed unless every rename is free of problems, so no file is ever overwritten.
    /// If a step fails, the steps already done are taken back. Blocks: run it off the main thread.
    public static func perform(_ renames: [Rename], in directory: URL) throws {
        let listing = directory.isRemote ? try SFTP.list(directory, showHidden: true)
                                         : try DirectoryLister.list(directory, showHidden: true)
        let existing = listing.filter { !$0.isParentLink }.map(\.name)
        let present = Set(existing)
        if let missing = renames.first(where: { !present.contains($0.from) }) {
            throw SFTPError(message: "\"\(missing.from)\" no longer exists.")
        }
        for (rename, problem) in zip(renames, problems(in: renames, existing: existing)) {
            if let problem {
                throw SFTPError(message: "Cannot rename \"\(rename.from)\" to \"\(rename.to)\": \(problem.text).")
            }
        }

        var done: [Rename] = []
        do {
            for step in steps(for: renames, existing: existing) {
                try Transfers.rename(directory.child(step.from), to: directory.child(step.to))
                done.append(step)
            }
        } catch {
            for step in done.reversed() {
                try? Transfers.rename(directory.child(step.to), to: directory.child(step.from))
            }
            throw error
        }
    }
}
