// swift-tools-version: 6.0
// The app's Hub sync (Nightdrive/Hub) as a package of its own, only for its tests: `swift test` on the Mac
// (tools/mac.sh tools/test.sh). The app compiles the same files itself, through the project's synchronized group.
import PackageDescription

let package = Package(
    name: "HubSync",
    platforms: [.macOS(.v14), .iOS(.v17)],
    targets: [
        .target(name: "HubSync", path: "Nightdrive/Hub"),
        .testTarget(name: "HubSyncTests", dependencies: ["HubSync"], path: "Tests/HubSyncTests"),
    ]
)
