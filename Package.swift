// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "DesktopPad",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "DesktopPad", linkerSettings: [.linkedLibrary("sqlite3")]),
        .testTarget(name: "DesktopPadTests", dependencies: ["DesktopPad"])
    ],
    swiftLanguageModes: [.v5]
)
