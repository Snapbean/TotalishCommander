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
        var endsWithPatternDot = false
        var index = pattern.startIndex
        while index < pattern.endIndex {
            let rest = pattern[index...]
            if rest.hasPrefix("[N]") {
                result += item.baseName
            } else if rest.hasPrefix("[E]") {
                // "[N].[E]" must not leave its dot on names without an extension. A dot of the name itself stays.
                if item.fileExtension.isEmpty && endsWithPatternDot { result.removeLast() }
                result += item.fileExtension
            } else if rest.hasPrefix("[C]") {
                result += counter
            } else if rest.hasPrefix("[D]") {
                result += date
            } else {
                result.append(pattern[index])
                endsWithPatternDot = pattern[index] == "."
                index = pattern.index(after: index)
                continue
            }
            endsWithPatternDot = false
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
            // Control characters (newline, NUL…) would also break the sftp batch commands.
            let hasControl = name.unicodeScalars.contains { $0.properties.generalCategory == .control }
            if name.isEmpty || name == "." || name == ".." || name.contains("/") || hasControl { return .invalid }
            if targets[key(name), default: 0] > 1 { return .duplicate }
            if occupied[key(name), default: 0] > 0 { return .exists }
            return nil
        }
    }

    /// The single renames to run, in an order in which no step meets an existing file. A file whose new name
    /// is still the old name of another one takes a detour over a temporary name, which resolves swaps and chains.
    static func steps(for renames: [Rename], existing: [String]) -> [Rename] {
        let changes = renames.filter { $0.from != $0.to }
        var sources: [String: Int] = [:]
        for change in changes { sources[key(change.from), default: 0] += 1 }
        var taken = Set((existing + changes.map(\.to)).map(key))
        var aside: [Rename] = [], direct: [Rename] = [], back: [Rename] = []
        for change in changes {
            // A name that only changes its case is its own old name: no detour. Unless the folder is
            // case-sensitive and holds a second file with these letters ("x" and "X") that is renamed too.
            let ownName = key(change.to) == key(change.from) && sources[key(change.from)] == 1
            guard sources[key(change.to)] != nil, !ownName else {
                direct.append(change)
                continue
            }
            var number = 0, temporary = ""
            repeat {
                number += 1
                temporary = "tc-rename-\(number).tmp" // not hidden: easy to find should it ever be left behind
            } while !taken.insert(key(temporary)).inserted
            aside.append(Rename(from: change.from, to: temporary))
            back.append(Rename(from: temporary, to: change.to))
        }
        return aside + direct + back
    }

    /// Every name in `directory` (local or remote), hidden files included. Blocks.
    public static func existingNames(in directory: URL) throws -> [String] {
        let listing = directory.isRemote ? try SFTP.list(directory, showHidden: true)
                                         : try DirectoryLister.list(directory, showHidden: true)
        return listing.filter { !$0.isParentLink }.map(\.name)
    }

    /// Renames inside `directory` (local or remote). The folder is listed again first, hidden files included,
    /// and nothing is renamed unless every rename is free of problems. Each step then refuses a target that
    /// appeared in the meantime, so no file is overwritten. The one exception: changing only the case of a
    /// name on a remote machine uses a rename that would replace a file created under that name since the listing.
    /// If a step fails, the steps already done are taken back. Blocks: run it off the main thread.
    public static func perform(_ renames: [Rename], in directory: URL) throws {
        let existing = try existingNames(in: directory)
        let present = Set(existing)
        if let missing = renames.first(where: { !present.contains($0.from) }) {
            throw SFTPError(message: "\"\(missing.from)\" no longer exists.")
        }
        for (rename, problem) in zip(renames, problems(in: renames, existing: existing)) {
            if let problem {
                throw SFTPError(message: "Cannot rename \"\(rename.from)\" to \"\(rename.to)\": \(problem.text).")
            }
        }

        try run(steps(for: renames, existing: existing)) { try rename($0, in: directory) }
    }

    /// One step. Fails when the target exists.
    static func rename(_ step: Rename, in directory: URL) throws {
        let source = directory.child(step.from), target = directory.child(step.to)
        if directory.isRemote {
            // On a case-insensitive server the non-replacing rename sees a case-only change as "exists".
            try SFTP.rename(source, to: target, replacing: key(step.from) == key(step.to))
        } else {
            try FileManager.default.moveItem(at: source, to: target)
        }
    }

    /// Runs the steps in order. When one fails, the steps already done are taken back in reverse order;
    /// if that fails too (say the connection is gone), the error names every file left under another name.
    static func run(_ steps: [Rename], rename: (Rename) throws -> Void) throws {
        var done: [Rename] = []
        var original: [String: String] = [:] // current name → original name, for every file touched
        func record(_ step: Rename) { original[step.to] = original.removeValue(forKey: step.from) ?? step.from }
        do {
            for step in steps {
                try rename(step)
                done.append(step)
                record(step)
            }
        } catch {
            for step in done.reversed() {
                let back = Rename(from: step.to, to: step.from)
                if (try? rename(back)) != nil { record(back) }
            }
            let stranded = original.filter { $0.key != $0.value }.map { "\"\($0.value)\" is now named \"\($0.key)\"." }
            guard !stranded.isEmpty else { throw error }
            throw SFTPError(message: error.localizedDescription + "\n\nNot everything could be put back:\n"
                            + stranded.sorted().joined(separator: "\n"))
        }
    }
}
