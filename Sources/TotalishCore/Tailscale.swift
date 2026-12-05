import Foundation

public struct TailscalePeer: Equatable, Sendable {
    public let name: String
    /// Short MagicDNS name, used as the ssh host (e.g. "miras-macbook-pro-1").
    public let host: String
    public let os: String
    public let online: Bool
}

/// Discovers machines on the tailnet via the `tailscale` CLI.
public enum Tailscale {
    static let cliPaths = [
        "/usr/local/bin/tailscale",
        "/opt/homebrew/bin/tailscale",
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
    ]

    /// Machines that can't run an SSH server are left out.
    static let unbrowsableOS: Set<String> = ["iOS", "android", "tvOS"]

    public static func peers() throws -> [TailscalePeer] {
        guard let cli = cliPaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw SFTPError(message: "Tailscale CLI not found. Install Tailscale or enable its CLI.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = ["status", "--json"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw SFTPError(message: "`tailscale status` failed. Is Tailscale running and logged in?")
        }
        return try parse(data)
    }

    /// Parses `tailscale status --json`: online machines first, then by name.
    public static func parse(_ json: Data) throws -> [TailscalePeer] {
        struct Node: Decodable {
            let HostName: String
            let DNSName: String
            let OS: String
            let Online: Bool?
        }
        struct Status: Decodable { let Peer: [String: Node]? }

        let status = try JSONDecoder().decode(Status.self, from: json)
        return (status.Peer ?? [:]).values
            .filter { !unbrowsableOS.contains($0.OS) }
            .map { node in
                let host = node.DNSName.split(separator: ".").first.map(String.init) ?? node.HostName
                return TailscalePeer(name: node.HostName, host: host.lowercased(), os: node.OS, online: node.Online ?? false)
            }
            .sorted { a, b in
                if a.online != b.online { return a.online }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }
}
