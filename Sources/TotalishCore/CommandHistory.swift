import Foundation

/// The commands run from the command bar, oldest first.
public struct CommandHistory: Sendable, Equatable {
    /// With more commands than this, the oldest are forgotten.
    public static let limit = 500

    public private(set) var commands: [String] = []

    public init() {}

    /// Reads the plain-text form: one command per line, oldest first. Empty lines and lines starting
    /// with "#" are ignored.
    public init(text: String) {
        for line in text.split(whereSeparator: \.isNewline) { add(String(line)) }
    }

    /// The plain-text form read by `init(text:)`.
    public var text: String {
        (Self.header + commands).joined(separator: "\n") + "\n"
    }

    private static let header = [
        "# Commands run from the command bar of TotalishCommander, oldest first.",
        "# One command per line; ↑ in the command bar starts at the last one. Edit or delete lines freely.",
        "# Lines starting with # are not commands; other than these three they are dropped when the file is next saved.",
    ]

    /// Adds `command` as the newest one, without the whitespace around it. Not kept: the command that was
    /// run just before, an empty one, one with a line break (the file has one command per line) and one
    /// starting with "#" (a comment for the shell and for the file).
    public mutating func add(_ command: String) {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if command.isEmpty || command.hasPrefix("#") || command.contains(where: \.isNewline) || command == commands.last {
            return
        }
        commands.append(command)
        if commands.count > Self.limit { commands.removeFirst(commands.count - Self.limit) }
    }
}

/// One walk through the history with ↑ and ↓, like a shell's: ↑ goes to older commands, ↓ back to newer
/// ones and, past the newest, to the line that was there when the walk began.
public struct CommandRecall: Sendable, Equatable {
    private let commands: [String]
    private let draft: String
    /// The place in `commands`; `commands.count` is the draft.
    private var index: Int

    /// Starts at `draft`, the line typed so far.
    public init(_ history: CommandHistory, draft: String) {
        commands = history.commands
        self.draft = draft
        index = commands.count
    }

    /// False before the first ↑ and after ↓ has come back to the draft.
    public var isBrowsing: Bool { index < commands.count }

    /// The next older command; nil when there is none.
    public mutating func older() -> String? {
        guard index > 0 else { return nil }
        index -= 1
        return commands[index]
    }

    /// The next newer command, after the newest the draft; nil when already at the draft.
    public mutating func newer() -> String? {
        guard isBrowsing else { return nil }
        index += 1
        return isBrowsing ? commands[index] : draft
    }
}
