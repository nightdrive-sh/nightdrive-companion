import Foundation
import XCTest

@testable import HubSync

/// Big files through the Hub in pieces (#5516, protocol.md › Big files): a recording over `big` goes as an upload, an
/// upload that broke off goes on from what the Hub has, a deletion on the Hub doesn't win over it, another file of
/// its name keeps it here (`conflict`), and a Hub from before uploads keeps one over 64 MiB here (`too_large`). Sizes
/// are made small through HubSync's `big` and `piece`.
final class BigUploadTests: XCTestCase {
    let device = "iPhone-1a2b3c"
    let big = 64 << 10, piece = 16 << 10

    func client(_ hub: TestHub, uploads: Bool = true) async throws -> HubClient {
        var client = hub.client
        let info = try await client.info()
        client.server = info.server
        client.chunk = uploads ? info.uploads?.chunk : nil
        return client
    }

    func sync(_ folder: HubFolder, _ client: HubClient) async throws -> HubReport {
        let newest = try await client.collections()
        return try await HubSync(hub: client, rule: RecorderInRule(device: device), folder: folder, big: big,
                                 piece: piece).run(server: client.server!, newest: newest[RecorderInRule.collection])
    }

    /// Bytes that differ piece by piece, so a piece sent at the wrong offset shows in the hash
    func sound(_ size: Int, seed: UInt8 = 1) -> Data {
        Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed) &+ $0 >> 9) })
    }

    var path: String { "\(device)/2026-12-20 09.14 iPhone 3f2a.m4a" }

    func testInPieces() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        let folder = tempFolder("iPhone")
        let data = sound(big * 3 + 123)
        try HubFolder.write(folder.file(RecorderInRule.collection, path), data)
        let c = try await client(hub)
        XCTAssertNotNil(c.chunk)

        let report = try await sync(folder, c)
        XCTAssertEqual(report.sent, 1)
        XCTAssertEqual(report.skipped, [:])
        let onHub = try await hub.get(path, collection: RecorderInRule.collection)
        XCTAssertEqual(onHub.body, data)
        XCTAssertEqual(onHub.hash, HubFolder.hash(data))
        // Agreed: nothing waits, and a sync again sends nothing
        XCTAssertEqual(HubSync.pending(RecorderInRule(device: device), in: folder), 0)
        let again = try await sync(folder, c)
        XCTAssertEqual(again.sent, 0)
    }

    func testGoesOnAfterABreak() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        let folder = tempFolder("iPhone")
        let data = sound(big * 2, seed: 7)
        try HubFolder.write(folder.file(RecorderInRule.collection, path), data)
        let c = try await client(hub)
        // An earlier sync sent two pieces and broke off
        let h = HubFolder.hash(data)
        let up = try await c.uploadStart(RecorderInRule.collection, path, hash: h, size: data.count)
        var got = try await c.uploadPiece(up.upload, offset: 0, data.prefix(piece))
        got = try await c.uploadPiece(up.upload, offset: got, data.subdata(in: piece..<(piece * 2)))
        XCTAssertEqual(got, piece * 2)

        let report = try await sync(folder, c)
        XCTAssertEqual(report.sent, 1)
        let onHub = try await hub.get(path, collection: RecorderInRule.collection)
        XCTAssertEqual(onHub.body, data)
        // The same upload went on: started again, it is the committed file's content, complete at once
        let after = try await c.uploadStart(RecorderInRule.collection, path, hash: h, size: data.count)
        XCTAssertEqual(after.received, data.count)
    }

    func testDeletedOnTheHubComesBack() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        let folder = tempFolder("iPhone")
        let first = sound(big + 1, seed: 3)
        let file = folder.file(RecorderInRule.collection, path)
        try HubFolder.write(file, first)
        let c = try await client(hub)
        _ = try await sync(folder, c)
        // The computer took it in (deleted it) while this device made another recording under the name
        let onHub = try await hub.get(path, collection: RecorderInRule.collection)
        _ = try await c.delete(RecorderInRule.collection, path, base: onHub.version)
        let second = sound(big * 2, seed: 4)
        try HubFolder.write(file, second)
        let report = try await sync(folder, c)
        XCTAssertEqual(report.sent, 1)
        let now = try await hub.get(path, collection: RecorderInRule.collection)
        XCTAssertEqual(now.body, second)
    }

    func testAnotherFileOfTheNameKeepsItHere() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        let folder = tempFolder("iPhone")
        let mine = sound(big * 2, seed: 5)
        let file = folder.file(RecorderInRule.collection, path)
        try HubFolder.write(file, mine)
        let c = try await client(hub)
        _ = try await hub.put(path, "another device's", base: 0, collection: RecorderInRule.collection)
        // The pull finds the Hub's file first and keeps this device's beside it: the recording is never lost
        _ = try? await sync(folder, c)
        let kept = HubFolder.scan(folder.root, accept: { _ in true }).values
        XCTAssertTrue(kept.contains(HubFolder.hash(mine)))
    }

    func testOldHubKeepsAnOverWholeFileHere() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        let folder = tempFolder("iPhone")
        let file = folder.file(RecorderInRule.collection, path)
        try HubFolder.write(file, Data("start".utf8))
        let f = try FileHandle(forWritingTo: file)
        try f.truncate(atOffset: UInt64(HubUpload.wholeMax + 1))      // sparse: 64 MiB + 1 of zeros
        try f.close()
        let c = try await client(hub, uploads: false)
        let report = try await sync(folder, c)
        XCTAssertEqual(report.sent, 0)
        XCTAssertEqual(report.skipped[path], "too_large")
        let onHub = try await hub.get(path, collection: RecorderInRule.collection)
        XCTAssertEqual(onHub.version, 0)
    }

    func testOldHubTakesASmallerBigFileWhole() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        let folder = tempFolder("iPhone")
        let data = sound(big * 2, seed: 9)
        try HubFolder.write(folder.file(RecorderInRule.collection, path), data)
        let report = try await sync(folder, try await client(hub, uploads: false))
        XCTAssertEqual(report.sent, 1)
        let onHub = try await hub.get(path, collection: RecorderInRule.collection)
        XCTAssertEqual(onHub.body, data)
    }

    func testHashReadInPieces() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hash-\(UUID().uuidString)")
        let data = sound((1 << 20) * 2 + 5)
        try data.write(to: url)
        XCTAssertEqual(HubFolder.hash(of: url), HubFolder.hash(data))
        XCTAssertNil(HubFolder.hash(of: FileManager.default.temporaryDirectory))
        XCTAssertNil(HubFolder.hash(of: url.appendingPathExtension("gone")))
    }
}
