import Foundation

/// What a command printed (stdout and stderr together) and its exit status.
public struct ShellOutput: Sendable {
    public let status: Int32
    public let output: String
}

/// Runs one-line commands in a panel's folder: locally in the login shell, remotely over the system `ssh`.
public enum Shell {
    /// Output beyond this is dropped, so a chatty command can't fill the memory.
    static let outputLimit = 1_000_000

    /// Quotes `text` as a single word for sh, bash, zsh and fish alike.
    /// Everything goes into single quotes except `'` and `\`, which are backslash-escaped outside of them:
    /// fish treats a backslash inside single quotes as an escape, POSIX shells don't.
    public static func quote(_ text: String) -> String {
        var result = "", plain = ""
        for character in text {
            if character == "'" || character == "\\" {
                if !plain.isEmpty { result += "'\(plain)'" }
                plain = ""
                result += "\\\(character)"
            } else {
                plain.append(character)
            }
        }
        if !plain.isEmpty || result.isEmpty { result += "'\(plain)'" }
        return result
    }

    /// The command line handed to the remote login shell: `command`, run in the folder `path`.
    static func remoteCommand(_ command: String, in path: String) -> String {
        "cd -- \(quote(path)) && \(command)"
    }

    /// The user's login shell, so PATH and friends are what they are in a terminal.
    static var loginShell: String {
        getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_shell) } ?? "/bin/zsh"
    }

    /// Runs `command` in `directory` and waits for it. Blocks: call it off the main thread.
    /// The command gets no terminal and no input.
    public static func run(_ command: String, in directory: URL) throws -> ShellOutput {
        let process = Process()
        if directory.isRemote {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = SFTP.sshOptions + [directory.host!, remoteCommand(command, in: directory.remotePath)]
        } else {
            process.executableURL = URL(fileURLWithPath: loginShell)
            process.arguments = ["-l", "-c", command]
            process.currentDirectoryURL = directory
        }
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        var data = Data()
        while case let chunk = pipe.fileHandleForReading.availableData, !chunk.isEmpty {
            data.append(chunk.prefix(outputLimit - data.count))
        }
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        if directory.isRemote, process.terminationStatus == 255 {
            throw SFTPError(message: "\(directory.host!): \(output.isEmpty ? "connection failed" : output)",
                            isConnectionFailure: true)
        }
        return ShellOutput(status: process.terminationStatus, output: output)
    }
}

/// A terminal app that "Open Terminal Here" can use.
public struct TerminalApp: Sendable {
    public let name: String
    public let bundleIdentifier: String
}

public enum Terminal {
    /// The first one is the default. All of them open a folder, and run a script, that is opened with them.
    public static let apps = [
        TerminalApp(name: "Terminal", bundleIdentifier: "com.apple.Terminal"),
        TerminalApp(name: "Ghostty", bundleIdentifier: "com.mitchellh.ghostty"),
        TerminalApp(name: "iTerm", bundleIdentifier: "com.googlecode.iterm2"),
        TerminalApp(name: "kitty", bundleIdentifier: "net.kovidgoyal.kitty"),
    ]

    /// A shell script that starts a login shell in the folder (in the home folder if that is gone);
    /// for a remote folder it logs in to the machine with ssh first. The script deletes itself.
    static func script(for directory: URL) -> String {
        let command: String
        if directory.isRemote {
            let remote = "cd -- \(Shell.quote(directory.remotePath)); exec \"$SHELL\" -l"
            command = "exec ssh -t \(Shell.quote(directory.host!)) \(Shell.quote(remote))"
        } else {
            command = "cd -- \(Shell.quote(directory.path)); exec \(Shell.quote(Shell.loginShell)) -l"
        }
        return """
            #!/bin/sh
            rm -f -- "$0"
            \(command)

            """
    }

    /// What to open with the terminal app to get a shell in `directory`: a local folder itself, which the
    /// app opens in a new window, or a script for a remote one. kitty expands `$NAME` in a folder path it is
    /// given, so such folders go through the script as well (kitty asks before it runs one).
    public static func target(for directory: URL) throws -> URL {
        directory.isRemote || directory.path.contains("$") ? try scriptFile(for: directory) : directory
    }

    /// Writes `script` to a temporary executable file; opening it with a terminal app runs it there.
    static func scriptFile(for directory: URL) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TotalishCommander-terminal/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(directory.host ?? "shell").command")
        try script(for: directory).write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file
    }
}
