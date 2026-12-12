// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "ShellDock",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.2.0"),
    ],
    targets: [
        .target(name: "SSHCore"),
        .executableTarget(name: "ShellDock", dependencies: ["SSHCore", "SwiftTerm"]),
        .testTarget(name: "SSHCoreTests", dependencies: ["SSHCore"]),
    ]
)
