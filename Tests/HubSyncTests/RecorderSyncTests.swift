import Foundation
import XCTest

@testable import HubSync

/// Recorder in the app (Nightdrive #5511): a recording made here waits in the Hub's queue (`recorder-in/<device>/`),
/// goes when the Hub answers, and is `sent` there; a computer taking it in deletes it, which removes the queue's copy
/// (never into the kept trash) and makes it `transcribing`; its transcript coming in Recorder's collection makes it
/// `done`, the WAVs never fetched. Another device's queue isn't fetched. With no Hub: waiting, delivered, its transcript
/// kept here. Names, the snippet, a recording made before the Hub was set, and Delete.
final class RecorderSyncTests: XCTestCase {
    let device = "iPhone-1a2b3c"

    func sync(_ folder: HubFolder, _ hub: TestHub, _ rule: any HubRule) async throws -> HubReport {
        var client = hub.client
        let info = try await client.info()
        client.server = info.server
        client.chunk = info.uploads?.chunk
        let newest = try await client.collections()
        return try await HubSync(hub: client, rule: rule, folder: folder).run(server: info.server!, newest: newest[rule.name])
    }

    func makeCopy(_ folder: HubFolder) -> RecorderCopy {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("recordings-\(UUID().uuidString)")
        return RecorderCopy(root: root, folder: folder, deviceID: device, deviceName: "iPhone")
    }

    func sound(_ bytes: String = "m4a sound") throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("made-\(UUID().uuidString).m4a")
        try Data(bytes.utf8).write(to: url)
        return url
    }

    func writer(_ folder: HubFolder) -> RecorderCopy.Write {
        { path, data in try HubFolder.write(folder.file(RecorderInRule.collection, path), data) }
    }

    let at = Date(timeIntervalSince1970: 1_797_000_000)     // 2026-12-10 …, in the test machine's own zone

    func testThroughTheHub() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        let folder = tempFolder("iPhone")
        let copy = makeCopy(folder)
        let name = try await copy.add(try sound(), seconds: 42.5, at: at, hub: true, write: writer(folder))
        XCTAssertTrue(name.hasSuffix(" iPhone"))
        XCTAssertEqual(copy.list().first?["state"] as? String, "waiting")

        let inRule = RecorderInRule(device: device)
        let report = try await sync(folder, hub, inRule)
        XCTAssertEqual(report.sent, 1)
        let path = "\(device)/\(name).m4a"
        let onHub = try await hub.get(path, collection: RecorderInRule.collection)
        XCTAssertEqual(String(decoding: onHub.body, as: UTF8.self), "m4a sound")
        XCTAssertEqual(copy.list().first?["state"] as? String, "sent")

        // A computer takes it in: the queue's copy deleted, a WAV and its transcript in Recorder's collection
        _ = try await hub.client.delete(RecorderInRule.collection, path, base: onHub.version)
        _ = try await hub.put(name + ".wav", "RIFF big", base: 0, collection: RecorderTextRule.collection)
        _ = try await sync(folder, hub, inRule)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.file(RecorderInRule.collection, path).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.kept("trash", RecorderInRule.collection).path))
        XCTAssertEqual(copy.list().first?["state"] as? String, "transcribing")

        _ = try await hub.put(name + ".txt", "[00:00] An idea.\n\n[01:02] Another.", base: 0,
                              collection: RecorderTextRule.collection)
        _ = try await hub.put("Desk talk.txt", "[00:00] From the computer.", base: 0, collection: RecorderTextRule.collection)
        let text = try await sync(folder, hub, RecorderTextRule())
        XCTAssertEqual(text.sent, 0)
        XCTAssertNil(folder.text(name + ".wav", RecorderTextRule.collection))      // never the WAVs
        let list = copy.list()
        let mine = try XCTUnwrap(list.first { $0["name"] as? String == name })
        XCTAssertEqual(mine["state"] as? String, "done")
        XCTAssertEqual(mine["snippet"] as? String, "An idea. Another.")
        XCTAssertEqual(mine["phone"] as? Bool, true)
        let theirs = try XCTUnwrap(list.first { $0["name"] as? String == "Desk talk" })
        XCTAssertEqual(theirs["phone"] as? Bool, false)
        XCTAssertTrue(theirs["audio"] is NSNull)
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(try copy.show(name)["transcript"] as? String, "[00:00] An idea.\n\n[01:02] Another.")
        XCTAssertThrowsError(try copy.show("../x"))
    }

    func testAnotherDevicesQueueIsntFetched() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        let folder = tempFolder("iPhone")
        _ = try await hub.put("iPad-9f9f9f/2026-12-10 09.00 iPad.m4a", "ipad's", base: 0,
                              collection: RecorderInRule.collection)
        _ = try await sync(folder, hub, RecorderInRule(device: device))
        XCTAssertNil(folder.text("iPad-9f9f9f/2026-12-10 09.00 iPad.m4a", RecorderInRule.collection))
    }

    func testWithoutAHub() async throws {
        let folder = tempFolder("iPhone")
        let copy = makeCopy(folder)
        let name = try await copy.add(try sound(), seconds: 3, at: at, hub: false, write: writer(folder))
        XCTAssertEqual(copy.list().first?["state"] as? String, "waiting")
        XCTAssertEqual(copy.undelivered(), [name])
        copy.delivered(name)
        XCTAssertEqual(copy.undelivered(), [])
        XCTAssertEqual(copy.list().first?["state"] as? String, "transcribing")
        XCTAssertEqual(copy.awaitingText(), [name])
        copy.keepText(name, "[00:00] Hello.")
        XCTAssertEqual(copy.list().first?["state"] as? String, "done")
        XCTAssertEqual(copy.awaitingText(), [])
    }

    func testMadeBeforeTheHubGoesToItsQueue() async throws {
        let folder = tempFolder("iPhone")
        let copy = makeCopy(folder)
        let name = try await copy.add(try sound(), seconds: 3, at: at, hub: false, write: writer(folder))
        await copy.settle(hub: true, write: writer(folder))
        XCTAssertEqual(copy.meta(name)?.hub, true)
        XCTAssertEqual(folder.text("\(device)/\(name).m4a", RecorderInRule.collection), "m4a sound")
        XCTAssertEqual(copy.undelivered(), [])
    }

    func testDeleteTakesTheQueuesCopyToo() async throws {
        let folder = tempFolder("iPhone")
        let copy = makeCopy(folder)
        let name = try await copy.add(try sound(), seconds: 3, at: at, hub: true, write: writer(folder))
        let removed = LockedList()
        try await copy.delete(name) { path in removed.add(path) }
        XCTAssertEqual(removed.items, ["\(device)/\(name).m4a"])
        XCTAssertNil(copy.audio(name))
        XCTAssertEqual(copy.list().count, 0)
        do {
            try await copy.delete(name) { _ in }
            XCTFail("deleted twice")
        } catch {}
    }

    func testNames() throws {
        let taken: Set<String> = ["2026-12-10 09.14 iPhone", "2026-12-10 09.14 iPhone (2)"]
        var c = DateComponents()
        (c.year, c.month, c.day, c.hour, c.minute) = (2026, 12, 10, 9, 14)
        let date = try XCTUnwrap(Calendar.current.date(from: c))
        XCTAssertEqual(RecorderCopy.name(at: date, device: "iPhone") { _ in false }, "2026-12-10 09.14 iPhone")
        XCTAssertEqual(RecorderCopy.name(at: date, device: "iPhone") { taken.contains($0) }, "2026-12-10 09.14 iPhone (3)")
        for bad in ["", ".x", "a/b", "../x", String(repeating: "x", count: 161)] {
            XCTAssertFalse(RecorderCopy.plain(bad), bad)
        }
        XCTAssertTrue(RecorderCopy.plain("Standup notes"))
    }

    func testSnippet() {
        XCTAssertEqual(RecorderCopy.snippet("[00:00] First.\n\n[1:02:03] Second line"), "First. Second line")
        XCTAssertEqual(RecorderCopy.snippet(nil), "")
        let long = RecorderCopy.snippet("[00:00] " + String(repeating: "word ", count: 60))
        XCTAssertTrue(long.hasSuffix("…"))
        XCTAssertLessThanOrEqual(long.count, RecorderCopy.snippet + 1)
    }
}

/// Paths a closure was given, from any thread
final class LockedList: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ s: String) { lock.withLock { list.append(s) } }
    var items: [String] { lock.withLock { list } }
}
