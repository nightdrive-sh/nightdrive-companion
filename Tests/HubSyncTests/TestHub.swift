import Foundation
import XCTest

@testable import HubSync

/// A real Hub (the nightdrive-hub repo's Python server) on 127.0.0.1 in a throwaway folder, for the tests that speak
/// HTTP to it. The repo is $NIGHTDRIVE_HUB or ../nightdrive-hub beside this one (tools/mac.sh copies it to the Mac too).
final class TestHub {
    static var repo: URL {
        if let env = ProcessInfo.processInfo.environment["NIGHTDRIVE_HUB"] { return URL(fileURLWithPath: env) }
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("nightdrive-hub")
    }

    static func cases(_ name: String) throws -> Data {
        try Data(contentsOf: repo.appendingPathComponent("tests/cases/\(name)"))
    }

    let dir: URL
    var data: URL { dir.appendingPathComponent("data") }
    private(set) var port = 0
    private var process: Process?
    private var exited: DispatchSemaphore?

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("hub-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try start()
    }

    var url: URL { URL(string: "http://127.0.0.1:\(port)")! }

    /// Starts the Hub: on a free port the first time, on the same one again after stop() (the device's address stays)
    func start() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", "-m", "hub", "serve", "--data", data.path, "--port", String(port)]
        p.currentDirectoryURL = Self.repo
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        // Signalled from Process's own queue: stop() waits on this, not waitUntilExit(), which spins the calling
        // thread's run loop and, called from an async test's cooperative thread, never woke after the Hub exited
        // (a suite hung 17 h in testQueueWhileOffline, #4214's 900 s limit, Nightdrive #4234)
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        try p.run()
        process = p
        exited = done
        // "hub: serving DATA on http://127.0.0.1:PORT, server ID"
        var line = Data()
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !line.contains(0x0a) {
            let chunk = out.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            line.append(chunk)
        }
        let text = String(decoding: line, as: UTF8.self)
        guard let r = text.range(of: #"127\.0\.0\.1:(\d+)"#, options: .regularExpression),
              let got = Int(text[r].split(separator: ":").last ?? "") else {
            p.terminate()
            throw XCTSkip("The Hub didn't start (python3 -m hub in \(Self.repo.path)): \(text)")
        }
        port = got
    }

    /// The Hub's process, for pause() and resume() from a sync's own thread (a @Sendable closure can't hold self)
    var pid: pid_t? { process?.processIdentifier }

    /// The Hub still there but no longer answering, as over a phone's VPN gone dark: a connection is taken, a request
    /// never answered (SIGSTOP)
    static func pause(_ pid: pid_t) { kill(pid, SIGSTOP) }
    static func resume(_ pid: pid_t) { kill(pid, SIGCONT) }

    func stop() {
        guard let p = process else { return }
        kill(p.processIdentifier, SIGCONT)      // a paused Hub takes no SIGTERM
        p.terminate()
        if exited?.wait(timeout: .now() + 5) == .timedOut, p.isRunning {
            kill(p.processIdentifier, SIGKILL)
            _ = exited?.wait(timeout: .now() + 5)
        }
        process = nil
        exited = nil
    }

    deinit {
        stop()
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: Asking it directly, as another device would

    var client: HubClient { HubClient(base: url) }

    func put(_ path: String, _ text: String, base: Int, collection: String = "tasks") async throws -> Int {
        let d = Data(text.utf8)
        return try await client.put(collection, path, d, base: base, hash: HubFolder.hash(d)).version
    }

    func get(_ path: String, collection: String = "tasks") async throws -> HubFileState {
        try await client.get(collection, path)
    }

    func text(_ path: String) async throws -> String? {
        let st = try await get(path)
        return st.version == 0 || st.deleted ? nil : String(decoding: st.body, as: UTF8.self)
    }
}

/// A device's copy in a throwaway folder
func tempFolder(_ device: String = "iPad") -> HubFolder {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("hub-copy-\(UUID().uuidString)")
    return HubFolder(root: root, device: device)
}

extension HubFolder {
    func text(_ path: String, _ collection: String = "tasks") -> String? {
        HubFolder.read(file(collection, path)).map { String(decoding: $0, as: UTF8.self) }
    }

    func put(_ path: String, _ text: String, _ collection: String = "tasks") throws {
        try HubFolder.write(file(collection, path), Data(text.utf8))
    }
}
