import Foundation
import os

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

    /// Test seam, nil unless a test sets it (the app never does): the shell that then stands in for the
    /// login shell of `SFTP.loopbackHost`, so the remote command lines can be run without a network,
    /// the way sshd runs them.
    static let loopbackShell = OSAllocatedUnfairLock<String?>(initialState: nil)

    /// The program that runs a command line on `host` when that is added as its last argument.
    static func remote(_ host: String) -> (executable: String, arguments: [String]) {
        if host == SFTP.loopbackHost, let shell = loopbackShell.withLock({ $0 }) { return (shell, ["-c"]) }
        return ("/usr/bin/ssh", SFTP.sshOptions + ["--", host]) // "--": a host is never read as an option
    }

    /// Starts `executable` with `arguments` and `text` as one more argument, which arrives byte for byte.
    /// `Process` alone can't do that: it hands arguments over in file-system representation, where "ö"
    /// becomes "o" and a combining mark, and a command would then look for other text and other names
    /// than were typed. So `/bin/sh` is started instead, reads `text` from its input and replaces itself
    /// with `executable`, which is left with an input that has ended. `arguments` must be plain ASCII.
    static func start(_ process: Process, _ executable: String, _ arguments: [String], last text: String) throws {
        let input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", #"exec "$@" "$(cat)""#, "sh", executable] + arguments
        process.standardInput = input
        try process.run()
        try? input.fileHandleForWriting.write(contentsOf: Data(text.utf8))
        try? input.fileHandleForWriting.close()
    }

    /// Runs `command` in `directory` and waits for it. Blocks: call it off the main thread.
    /// The command gets no terminal and no input. Cancelling `progress` terminates it.
    public static func run(_ command: String, in directory: URL, progress: TransferProgress? = nil) throws -> ShellOutput {
        let process = Process()
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        if directory.isRemote {
            let remote = remote(directory.host!)
            try start(process, remote.executable, remote.arguments, last: remoteCommand(command, in: directory.remotePath))
        } else {
            process.currentDirectoryURL = directory
            try start(process, loginShell, ["-l", "-c"], last: command)
        }
        // The process leads its own process group, so this also ends what the command started.
        progress?.onInterrupt { kill(-process.processIdentifier, SIGTERM) }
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
