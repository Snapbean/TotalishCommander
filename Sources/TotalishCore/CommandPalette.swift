import Foundation

/// Fuzzy matching for the command palette: the query's characters must occur in the text in that order.
public enum FuzzyMatch {
    /// How well `query` matches `text`, or nil when it does not. Case and whitespace in the query are
    /// ignored; an empty query matches everything with score 0. Characters at the start of a word and,
    /// a little more, characters following each other score higher: "mt" and "trash" both find
    /// "Move to Trash…", and "so" prefers "Sort by Name" to "Same Folder in Other Panel".
    public static func score(_ query: String, in text: String) -> Int? {
        let query = Array(query.lowercased().filter { !$0.isWhitespace })
        let text = Array(text.lowercased())
        guard !query.isEmpty else { return 0 }

        // best[j]: the best score for the query so far with its last character matched at text[j].
        var best = [Int?](repeating: nil, count: text.count)
        for (i, character) in query.enumerated() {
            var next = [Int?](repeating: nil, count: text.count)
            for j in text.indices where text[j] == character {
                let wordStart = j == 0 || !(text[j - 1].isLetter || text[j - 1].isNumber)
                let own = wordStart ? 10 : 1
                if i == 0 {
                    next[j] = own
                } else if let before = (0..<j).compactMap({ k in best[k].map { $0 + (k == j - 1 ? 10 : 0) } }).max() {
                    next[j] = before + own
                }
            }
            best = next
        }
        return best.compactMap { $0 }.max()
    }

    /// The items matching `query`, best first; equally good matches keep their order.
    public static func filter<T>(_ items: [T], query: String, text: (T) -> String) -> [T] {
        items.enumerated()
            .compactMap { index, item in score(query, in: text(item)).map { (item: item, score: $0, index: index) } }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .map(\.item)
    }

    /// The row the cursor starts on in a filtered list, given which rows can be run; nil for no rows.
    /// A typed query selects its best match even when that is disabled, so that Return never runs
    /// a weaker match instead. Only the unfiltered list skips ahead to the first row that can be run.
    public static func initialRow(query: String, enabled: [Bool]) -> Int? {
        guard !enabled.isEmpty else { return nil }
        return query.allSatisfy(\.isWhitespace) ? enabled.firstIndex(of: true) ?? 0 : 0
    }
}

/// Renders a menu key equivalent the way the README writes it: "⌘⇧G", "F5", "⌥F1".
public enum KeyShortcut {
    public struct Modifiers: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let control = Modifiers(rawValue: 1)
        public static let option = Modifiers(rawValue: 2)
        public static let command = Modifiers(rawValue: 4)
        public static let shift = Modifiers(rawValue: 8)
        /// The fn / globe key, as in the system's "Emoji & Symbols" item.
        public static let function = Modifiers(rawValue: 16)
    }

    /// Keys that do not print as themselves, by their AppKit key-equivalent character.
    private static let names: [Character: String] = [
        "\u{08}": "⌫", "\u{7F}": "⌦", "\u{F728}": "⌦", "\r": "↩", "\t": "Tab", "\u{19}": "Tab",
        " ": "Space", "\u{1B}": "Esc",
    ]

    /// `key` is a menu item's key equivalent: a character, where an uppercase letter implies Shift and
    /// U+F704… are the function keys. An empty key (no shortcut) gives an empty string.
    public static func symbols(key: String, modifiers: Modifiers) -> String {
        guard let character = key.first, let scalar = character.unicodeScalars.first else { return "" }
        var modifiers = modifiers
        if character.isLetter, character.isUppercase { modifiers.insert(.shift) }
        if character == "\u{19}" { modifiers.insert(.shift) } // back-tab

        let name: String
        if (0xF704...0xF726).contains(scalar.value) {
            name = "F\(scalar.value - 0xF703)"
        } else {
            name = names[character] ?? key.uppercased()
        }
        let symbols: [(Modifiers, String)] = [
            (.function, "fn "), (.control, "⌃"), (.option, "⌥"), (.command, "⌘"), (.shift, "⇧"),
        ]
        return symbols.filter { modifiers.contains($0.0) }.map(\.1).joined() + name
    }
}
