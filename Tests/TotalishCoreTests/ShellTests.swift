import Foundation
import Testing
@testable import TotalishCore

/// A folder name with everything a shell could trip over.
private let awkwardName = #"sp ace 'q' "d" $HOME `id` \b & ü文🎉"#

/// Runs `executable` and returns its stdout.
private func output(of executable: String, _ arguments: [String], environment: [String: String]? = nil) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    if let environment { process.environment = environment }
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

/// The shells to check quoting against; fish only where it is installed.
private let shells = ["/bin/sh", "/bin/bash", "/bin/zsh", "/opt/homebrew/bin/fish", "/usr/local/bin/fish", "/usr/bin/fish"]
    .filter { FileManager.default.isExecutableFile(atPath: $0) }

@Test func quotesShellWords() {
    #expect(Shell.quote("plain") == "'plain'")
    #expect(Shell.quote("") == "''")
    #expect(Shell.quote("a b") == "'a b'")
    #expect(Shell.quote("it's") == #"'it'\''s'"#)
    #expect(Shell.quote(#"a\b"#) == #"'a'\\'b'"#)
    #expect(Shell.quote(#"\"#) == #"\\"#)
    #expect(Shell.quote("$HOME") == "'$HOME'")
    #expect(Shell.remoteCommand("ls -l", in: "/srv/my data") == "cd -- '/srv/my data' && ls -l")
}

@Test func quotedWordsSurviveEveryShell() throws {
    let words = [
        "plain", "", "a b", "  lead and trail  ", "it's", "'", "''", #"say "hi""#, "$HOME ${x} $(id) `id`",
        #"back\slash"#, #"end\"#, #"\\double"#, #"\'"#, "ünï 文件 🎉", "two\nlines", "tab\there", "-dash", "~", "*?[x]{a,b}",
        "a;b&c|d>e<f", "#x", "!x", "%x", awkwardName,
    ]
    for shell in shells {
        for word in words {
            #expect(try output(of: shell, ["-c", "printf %s \(Shell.quote(word))"]) == word, "\(shell): \(word)")
        }
    }
}

@Test func runsLocalCommandInFolder() throws {
    let s = try Sandbox()
    let dir = try s.dir(awkwardName)
    let result = try Shell.run("touch made.txt; echo to-out; echo to-err >&2; exit 3", in: dir)
    #expect(result.status == 3)
    #expect(result.output.contains("to-out") && result.output.contains("to-err"))
    #expect(s.exists("\(awkwardName)/made.txt"))

    #expect(try Shell.run("true", in: dir).output == "")
    #expect(try Shell.run("no-such-command-tc", in: dir).status != 0)
    #expect(throws: (any Error).self) { try Shell.run("true", in: s.root.appendingPathComponent("missing")) }
}

@Test func limitsCommandOutput() throws {
    let result = try Shell.run("head -c 3000000 /dev/zero", in: FileManager.default.temporaryDirectory)
    #expect(result.status == 0 && result.output.utf8.count == Shell.outputLimit)
}

@Test func writesTerminalScript() throws {
    // The folder is quoted once for the remote shell, and that command line once more for the local one.
    #expect(Terminal.script(for: .remote(host: "workserver", path: "/srv/it's here")) == #"""
        #!/bin/sh
        rm -f -- "$0"
        exec ssh -t 'workserver' 'cd -- '\''/srv/it'\'\\\'\''s here'\''; exec "$SHELL" -l'

        """#)
    #expect(Terminal.script(for: URL(fileURLWithPath: "/tmp/it's $here")) == """
        #!/bin/sh
        rm -f -- "$0"
        cd -- '/tmp/it'\\''s $here'; exec \(Shell.quote(Shell.loginShell)) -l

        """)
}

@Test func choosesWhatTheTerminalAppOpens() throws {
    let plain = URL(fileURLWithPath: "/tmp/sp ace 'q' ü")
    #expect(try Terminal.target(for: plain) == plain)
    let script = try Terminal.target(for: URL(fileURLWithPath: "/tmp/costs $HOME"))
    #expect(script.lastPathComponent == "shell.command" && !script.path.contains("$"))
    let remote = try Terminal.target(for: .remote(host: "workserver", path: "/srv"))
    #expect(remote.isFileURL && remote.lastPathComponent == "workserver.command")
    for file in [script, remote] { try FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
}

/// Runs the script for a local folder; the login shell it ends in is asked where it is.
@Test func localTerminalScriptEntersTheFolder() throws {
    let s = try Sandbox()
    let dir = try s.dir(awkwardName)
    let script = try Terminal.scriptFile(for: dir)
    #expect(FileManager.default.isExecutableFile(atPath: script.path))
    let process = Process()
    process.executableURL = script
    let input = Pipe(), pipe = Pipe()
    process.standardInput = input
    process.standardOutput = pipe
    try process.run()
    input.fileHandleForWriting.write(Data("pwd\n".utf8))
    try input.fileHandleForWriting.close()
    let printed = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    #expect(printed.contains("/\(awkwardName)\n"))
    #expect(!FileManager.default.fileExists(atPath: script.path)) // the script removed itself
}

/// Runs the script with a stand-in `ssh` that hands the remote command to a real shell, the way sshd does.
@Test func sshScriptEntersTheFolder() throws {
    for shell in shells {
        let s = try Sandbox()
        let dir = try s.dir(awkwardName)
        let ssh = try s.file("bin/ssh", """
            #!/bin/sh
            printf %s "$1 $2" > "$TC_OUT/args"
            exec "$TC_REMOTE_SHELL" -c "$3"
            """)
        // Stands in for the remote login shell that the script starts in the folder.
        let login = try s.file("bin/login", """
            #!/bin/sh
            printf %s "$1" > "$TC_OUT/flag"
            pwd > "$TC_OUT/pwd"
            """)
        for file in [ssh, login] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let script = try Terminal.scriptFile(for: .remote(host: "workserver", path: dir.path))
        #expect(FileManager.default.isExecutableFile(atPath: script.path))
        _ = try output(of: script.path, [], environment: [
            "PATH": "\(s.root.path)/bin:/usr/bin:/bin", "SHELL": login.path,
            "TC_OUT": s.root.path, "TC_REMOTE_SHELL": shell,
        ])
        #expect(s.read("args") == "-t workserver", "\(shell)")
        #expect(s.read("flag") == "-l", "\(shell)")
        #expect(s.read("pwd")?.hasSuffix("/\(awkwardName)\n") == true, "\(shell)")
        #expect(!FileManager.default.fileExists(atPath: script.path)) // the script removed itself
    }
}

/// Opt-in like `remoteRoundTrip`: `TC_REMOTE_TEST_HOST=workserver swift test`. Needs a POSIX-like remote shell.
@Test(.enabled(if: ProcessInfo.processInfo.environment["TC_REMOTE_TEST_HOST"] != nil))
func runsRemoteCommandInFolder() throws {
    let host = ProcessInfo.processInfo.environment["TC_REMOTE_TEST_HOST"]!
    let base = ProcessInfo.processInfo.environment["TC_REMOTE_TEST_DIR"] ?? "/tmp"
    let remoteRoot = URL.remote(host: host, path: "\(base)/tc-shell-\(UUID().uuidString)")
    let dir = remoteRoot.child(awkwardName)
    try SFTP.makeDirectory(dir)
    defer { try? SFTP.remove(remoteRoot, isDirectory: true) }

    let result = try Shell.run("touch 'made here.txt' && pwd", in: dir)
    #expect(result.status == 0)
    #expect(result.output == dir.remotePath + "\n")
    #expect(try SFTP.list(dir, showHidden: true).map(\.name) == ["..", "made here.txt"])

    let failed = try Shell.run("ls no-such-file-tc", in: dir)
    #expect(failed.status != 0 && failed.output.contains("no-such-file-tc"))
    // A folder that is gone: the command must not run somewhere else.
    let gone = try Shell.run("touch stray.txt", in: remoteRoot.child("missing"))
    #expect(gone.status != 0)
    #expect(try SFTP.item(at: remoteRoot.child("stray.txt")) == nil)

    #expect(throws: SFTPError.self) { try Shell.run("true", in: .remote(host: "no-such-host-tc.invalid", path: "/")) }
}
