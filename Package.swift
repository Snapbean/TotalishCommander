// swift-tools-version:6.2
import Foundation
import PackageDescription

// Command Line Tools (no Xcode) intermittently fail to locate the swift-testing macro plugin.
// Point the compiler at it explicitly when that toolchain is in use.
let cltTestingPlugins = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: cltTestingPlugins)
    ? [.unsafeFlags(["-plugin-path", cltTestingPlugins])]
    : []

let package = Package(
    name: "TotalishCommander",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "TotalishCore"),
        .executableTarget(name: "TotalishCommander", dependencies: ["TotalishCore"]),
        .testTarget(name: "TotalishCoreTests", dependencies: ["TotalishCore"], swiftSettings: testSettings),
        .testTarget(name: "TotalishCommanderTests", dependencies: ["TotalishCommander", "TotalishCore"],
                    swiftSettings: testSettings),
    ]
)
