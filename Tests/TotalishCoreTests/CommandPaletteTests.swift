import Foundation
import Testing
@testable import TotalishCore

struct CommandPaletteTests {
    let commands = [
        "Quick Look Files", "Copy… Files", "Move… Files", "Move to Trash… Files", "Copy Edit",
        "Sort by Name View", "Dark View › Appearance", "Go to Folder… Go", "Same Folder in Other Panel Go",
    ]

    private func matches(_ query: String) -> [String] {
        FuzzyMatch.filter(commands, query: query) { $0 }
    }

    @Test func matchesCharactersInOrder() {
        #expect(FuzzyMatch.score("mtt", in: "Move to Trash…") != nil)
        #expect(FuzzyMatch.score("trash", in: "Move to Trash…") != nil)
        #expect(FuzzyMatch.score("tm", in: "Move to Trash…") == nil)
        #expect(FuzzyMatch.score("movex", in: "Move to Trash…") == nil)
        #expect(FuzzyMatch.score("x", in: "") == nil)
    }

    @Test func ignoresCaseAndSpacesInTheQuery() {
        #expect(FuzzyMatch.score("QUICK", in: "Quick Look") == FuzzyMatch.score("quick", in: "Quick Look"))
        #expect(FuzzyMatch.score("go to", in: "Go to Folder…") == FuzzyMatch.score("goto", in: "Go to Folder…"))
        #expect(FuzzyMatch.score(" q l ", in: "Quick Look") == FuzzyMatch.score("ql", in: "Quick Look"))
    }

    @Test func emptyQueryMatchesEverythingInOrder() {
        #expect(FuzzyMatch.score("", in: "Copy…") == 0)
        #expect(FuzzyMatch.score("   ", in: "") == 0)
        #expect(matches("") == commands)
        #expect(FuzzyMatch.filter([String](), query: "a") { $0 }.isEmpty)
    }

    @Test func prefersWordStartsAndRuns() {
        // Initials beat the same letters scattered inside words.
        #expect(FuzzyMatch.score("mt", in: "Move to Trash…")! > FuzzyMatch.score("mt", in: "Format")!)
        // A run beats the same letters spread out.
        #expect(FuzzyMatch.score("sort", in: "Sort by Name")! > FuzzyMatch.score("sort", in: "Show a rotated thing")!)
        // The best placement counts, not the first one: "to" is a word of its own here.
        #expect(FuzzyMatch.score("to", in: "Photo to Trash")! > FuzzyMatch.score("to", in: "Photos")!)
    }

    @Test func ranksBestFirstAndKeepsMenuOrderForTies() {
        #expect(matches("mt").first == "Move to Trash… Files")
        #expect(matches("so").prefix(2) == ["Sort by Name View", "Same Folder in Other Panel Go"])
        #expect(matches("copy") == ["Copy… Files", "Copy Edit"])
        #expect(matches("dark") == ["Dark View › Appearance"])
        #expect(matches("appearance") == ["Dark View › Appearance"])
        #expect(matches("zzz").isEmpty)
    }

    @Test func typedQuerySelectsItsBestMatchEvenWhenDisabled() {
        // "trash" with the cursor on "..": Move to Trash… (disabled) leads; Return must not run row 1.
        #expect(FuzzyMatch.initialRow(query: "trash", enabled: [false, true, true]) == 0)
        #expect(FuzzyMatch.initialRow(query: "trash", enabled: [false]) == 0)
        // The unfiltered list starts on the first row that can be run.
        #expect(FuzzyMatch.initialRow(query: "", enabled: [false, false, true]) == 2)
        #expect(FuzzyMatch.initialRow(query: "  ", enabled: [false, true]) == 1)
        #expect(FuzzyMatch.initialRow(query: "", enabled: [false, false]) == 0)
        #expect(FuzzyMatch.initialRow(query: "", enabled: []) == nil)
        #expect(FuzzyMatch.initialRow(query: "x", enabled: []) == nil)
    }

    @Test func matchesSpecialCharacters() {
        #expect(FuzzyMatch.score("…", in: "Copy…") != nil)
        #expect(FuzzyMatch.score("über", in: "Über TotalishCommander") != nil)
        #expect(FuzzyMatch.score("a›d", in: "Appearance › Dark") != nil)
        #expect(FuzzyMatch.score("host:/tmp", in: "Open host:/tmp/my folder") != nil)
    }

    @Test func rendersShortcutsAsSymbols() {
        func fkey(_ n: UInt32) -> String { String(Character(UnicodeScalar(0xF703 + n)!)) }

        #expect(KeyShortcut.symbols(key: fkey(5), modifiers: []) == "F5")
        #expect(KeyShortcut.symbols(key: fkey(6), modifiers: .shift) == "⇧F6")
        #expect(KeyShortcut.symbols(key: fkey(1), modifiers: .option) == "⌥F1")
        #expect(KeyShortcut.symbols(key: fkey(12), modifiers: []) == "F12")
        #expect(KeyShortcut.symbols(key: "k", modifiers: .command) == "⌘K")
        #expect(KeyShortcut.symbols(key: "1", modifiers: .command) == "⌘1")
        #expect(KeyShortcut.symbols(key: "=", modifiers: .command) == "⌘=")
        #expect(KeyShortcut.symbols(key: ".", modifiers: [.command, .shift]) == "⌘⇧.")
        #expect(KeyShortcut.symbols(key: "t", modifiers: [.control, .option, .command, .shift]) == "⌃⌥⌘⇧T")
    }

    @Test func uppercaseKeyImpliesShift() {
        #expect(KeyShortcut.symbols(key: "G", modifiers: .command) == "⌘⇧G")
        #expect(KeyShortcut.symbols(key: "G", modifiers: [.command, .shift]) == "⌘⇧G")
        #expect(KeyShortcut.symbols(key: "g", modifiers: .command) == "⌘G")
    }

    @Test func rendersNamedKeysAndNoShortcut() {
        #expect(KeyShortcut.symbols(key: "", modifiers: .command) == "")
        #expect(KeyShortcut.symbols(key: "\u{08}", modifiers: .command) == "⌘⌫")
        #expect(KeyShortcut.symbols(key: "\u{7F}", modifiers: .command) == "⌘⌦") // forward delete
        #expect(KeyShortcut.symbols(key: "\u{F728}", modifiers: []) == "⌦")
        #expect(KeyShortcut.symbols(key: "\t", modifiers: .control) == "⌃⇥")
        #expect(KeyShortcut.symbols(key: "\t", modifiers: [.control, .shift]) == "⌃⇧⇥")
        #expect(KeyShortcut.symbols(key: "\u{19}", modifiers: .control) == "⌃⇧⇥")
        #expect(KeyShortcut.symbols(key: "\r", modifiers: [.option, .shift]) == "⌥⇧↩")
        #expect(KeyShortcut.symbols(key: " ", modifiers: []) == "Space")
        #expect(KeyShortcut.symbols(key: "\r", modifiers: .command) == "⌘↩")
        #expect(KeyShortcut.symbols(key: "e", modifiers: .function) == "fn E")
    }
}
