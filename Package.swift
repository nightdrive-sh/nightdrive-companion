// swift-tools-version: 6.0
// The app's Hub sync (Nightdrive/Hub), its copy of Companion's page (Nightdrive/Web) and its notifications (Push) as
// packages, only for their tests: `swift test` on the Mac (tools/mac.sh tools/test.sh). The app compiles the same files
// itself, through the project's synchronized groups.
import PackageDescription

let package = Package(
    name: "HubSync",
    platforms: [.macOS(.v14), .iOS(.v17)],
    targets: [
        .target(name: "HubSync", path: "Nightdrive/Hub"),
        .testTarget(name: "HubSyncTests", dependencies: ["HubSync"], path: "Tests/HubSyncTests"),
        // The app's copy of Companion's page (Nightdrive #4071): what goes on to the computer, and the manifest's names
        .target(name: "WebCopy", path: "Nightdrive/Web"),
        .testTarget(name: "WebCopyTests", dependencies: ["WebCopy"], path: "Tests/WebCopyTests"),
        // The notifications (Nightdrive #4360): decryption, the payload, and keeping the computers subscribed
        .target(name: "Push", path: "Push"),
        .testTarget(name: "PushTests", dependencies: ["Push"], path: "Tests/PushTests", resources: [.copy("Fixtures")]),
    ]
)
