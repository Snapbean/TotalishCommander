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
    static let truncationNote = "\n… output truncated after 1 MB\n"

    /// Quotes `text` as a single word for sh, bash, zsh and fish alike.
    /// Everything goes into single quotes except `'` and `\`, which are backslash-escaped outside of them:
    /// fish treats a backslash inside single quotes as an escape, POSIX shells don't.
    /// Works on Unicode scalars, not Characters: a quote followed by a combining mark is one Character
    /// that isn't equal to "'", yet the shell still sees the quote.
    public static func quote(_ text: String) -> String {
        var result = "", plain = ""
        for scalar in text.unicodeScalars {
            if scalar == "'" || scalar == "\\" {
                if !plain.isEmpty { result += "'\(plain)'" }
                plain = ""
                result += "\\\(scalar)"
            } else {
                plain.unicodeScalars.append(scalar)
            }
        }
        if !plain.isEmpty || result.isEmpty { result += "'\(plain)'" }
        return result
    }

    /// The command line handed to the remote login shell: `command`, run in the folder `path`.
    /// If the folder is gone nothing runs at all, however many statements the command has.
    static func remoteCommand(_ command: String, in path: String) -> String {
        "cd -- \(quote(path)) || exit\n\(command)"
    }

    /// The user's login shell, so PATH and friends are what they are in a terminal.
    static var loginShell: String {
        getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_shell) } ?? "/bin/zsh"
    }

    /// Runs `command` in `directory` and waits for it. Blocks: call it off the main thread.
    /// The command gets no terminal and no input. Cancelling `progress` terminates it.
    public static func run(_ command: String, in directory: URL, progress: TransferProgress? = nil) throws -> ShellOutput {
        let process = Process()
        if directory.isRemote {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = SFTP.sshOptions + ["--", directory.host!, remoteCommand(command, in: directory.remotePath)]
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
        // The process leads its own process group, so this also ends what the command started.
        progress?.onInterrupt { _ in kill(-process.processIdentifier, SIGTERM) }
        defer { progress?.onInterrupt(nil) }
        let output = collect(pipe.fileHandleForReading.fileDescriptor, from: process)
        process.waitUntilExit()
        // ssh reports its own failures with 255, but so may the remote command: tell them apart by who spoke.
        if directory.isRemote, process.terminationStatus == 255, output.isEmpty || output.hasPrefix("ssh:") {
            throw SFTPError(message: "\(directory.host!): \(output.isEmpty ? "connection failed" : output)",
                            isConnectionFailure: true)
        }
        return ShellOutput(status: process.terminationStatus, output: output)
    }

    /// Reads what `process` writes to `descriptor` until the process exits. Not until the end of the pipe:
    /// a background child (`server &`) keeps the pipe open long after the command line is done.
    private static func collect(_ descriptor: Int32, from process: Process) -> String {
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        var data = Data(), truncated = false, done = false
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while !done {
            // Once the process has exited, one more pass picks up everything it wrote.
            done = !process.isRunning
            var poller = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            _ = poll(&poller, 1, 100)
            while case let count = read(descriptor, &buffer, buffer.count), count >= 0 {
                if count == 0 { done = true; break } // end of the pipe
                let room = outputLimit - data.count
                data.append(contentsOf: buffer[..<min(count, room)])
                if count > room { truncated = true }
            }
        }
        return String(decoding: data, as: UTF8.self) + (truncated ? truncationNote : "")
    }
}

/// A terminal app that "Open Terminal Here" can use.
public struct TerminalApp: Sendable {
    public let name: String
    public let bundleIdentifier: String
}

public enum Terminal {
    static let kitty = TerminalApp(name: "kitty", bundleIdentifier: "net.kovidgoyal.kitty")

    /// The first one is the default. They are handed a folder or a script to open; Terminal and kitty
    /// are known to open a window in the folder and to run the script.
    public static let apps = [
        TerminalApp(name: "Terminal", bundleIdentifier: "com.apple.Terminal"),
        TerminalApp(name: "Ghostty", bundleIdentifier: "com.mitchellh.ghostty"),
        TerminalApp(name: "iTerm", bundleIdentifier: "com.googlecode.iterm2"),
        kitty,
    ]

    /// A shell script that starts a login shell in the folder (in the home folder if that is gone);
    /// for a remote folder it logs in to the machine with ssh first. The script deletes itself and its folder.
    static func script(for directory: URL) -> String {
        let command: String
        if directory.isRemote {
            let remote = "cd -- \(Shell.quote(directory.remotePath)); exec \"$SHELL\" -l"
            command = "exec ssh -t -- \(Shell.quote(directory.host!)) \(Shell.quote(remote))"
        } else {
            command = "cd -- \(Shell.quote(directory.path)); exec \(Shell.quote(Shell.loginShell)) -l"
        }
        return """
            #!/bin/sh
            rm -f -- "$0"
            rmdir -- "$(dirname -- "$0")"
            \(command)

            """
    }

    /// What to open with `app` to get a shell in `directory`: a local folder itself, which the app opens
    /// in a new window, or a script for a remote one. kitty expands `$NAME` in a folder path it is given,
    /// so there such folders go through the script as well (kitty asks before it runs one).
    public static func target(for directory: URL, with app: TerminalApp) throws -> URL {
        let expands = app.bundleIdentifier == kitty.bundleIdentifier && directory.path.contains("$")
        return directory.isRemote || expands ? try scriptFile(for: directory) : directory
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
