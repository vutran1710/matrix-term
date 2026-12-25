// swift-tools-version: 6.0
// Builds with the Command Line Tools alone; scripts/build.sh wraps the binary in an app bundle.
import PackageDescription

let package = Package(
    name: "MatrixTerminal",
    platforms: [.macOS(.v14)],
    targets: [
        .binaryTarget(
            name: "GhosttyVt",
            url: "https://release.files.ghostty.org/libghostty-vt/1.1.0/ghostty-vt-1.1.0.xcframework.zip",
            checksum: "b5f38b438b152a9814ecb17b97b8303e61a56533613034f4486af4395def236a"
        ),
        .target(name: "CPty"),
        .target(name: "MatrixCore", dependencies: ["CPty", "GhosttyVt"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "MatrixUI", dependencies: ["MatrixCore", "GhosttyVt"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "MatrixTerminal", dependencies: ["MatrixUI"], swiftSettings: [.swiftLanguageMode(.v5)]),
        // Developer tool: drives the real window for measurements and screenshots. Not shipped.
        .executableTarget(name: "Probe", dependencies: ["MatrixUI"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "MatrixCoreTests", dependencies: ["MatrixCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
