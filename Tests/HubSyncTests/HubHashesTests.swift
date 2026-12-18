import Foundation
import XCTest

@testable import HubSync

/// A scan's hashes of big files kept by their stat (HubHashes, Nightdrive #5387): a big file not touched since the
/// last scan isn't read again, one changed is, a small one always is; and a write answers before the count of what
/// waits, which follows on the status.
final class HubHashesTests: XCTestCase {
    let rule = TasksRule()

    private func scan(_ folder: HubFolder) -> [String: String] {
        HubFolder.scan(folder.files("tasks"), accept: rule.accept, hashes: HubHashes(folder, "tasks"))
    }

    /// The kept entry's hash replaced by a made-up one: a scan that gives it back took it from the stat, unread
    private func forge(_ folder: HubFolder, _ path: String) throws {
        let url = folder.state.appendingPathComponent("hashes/tasks.json")
        var kept = try JSONDecoder().decode([String: HubHashes.Entry].self, from: Data(contentsOf: url))
        let e = try XCTUnwrap(kept[path])
        kept[path] = HubHashes.Entry(key: e.key, h: "kept")
        try JSONEncoder().encode(kept).write(to: url)
    }

    func testBigFileHashedOnceUntilItChanges() throws {
        let folder = tempFolder()
        let big = Data(repeating: 7, count: Int(HubHashes.cached) + 10)
        try folder.put("work/a.files/photo.jpg", String(decoding: big, as: UTF8.self))
        let real = try XCTUnwrap(scan(folder)["work/a.files/photo.jpg"])
        XCTAssertEqual(real, HubFolder.hash(try Data(contentsOf: folder.file("tasks", "work/a.files/photo.jpg"))))

        try forge(folder, "work/a.files/photo.jpg")
        XCTAssertEqual(scan(folder)["work/a.files/photo.jpg"], "kept")       // the same stat: not read again

        // Changed (another content of the same size, written anew): read again
        try folder.put("work/a.files/photo.jpg", String(decoding: Data(repeating: 8, count: big.count), as: UTF8.self))
        let again = try XCTUnwrap(scan(folder)["work/a.files/photo.jpg"])
        XCTAssertNotEqual(again, "kept")
        XCTAssertNotEqual(again, real)
    }

    func testSmallFileAlwaysHashed() throws {
        let folder = tempFolder()
        try folder.put("work/a.ics", "small")
        XCTAssertNotNil(scan(folder)["work/a.ics"])
        let url = folder.state.appendingPathComponent("hashes/tasks.json")
        let kept = HubFolder.read(url).flatMap { try? JSONDecoder().decode([String: HubHashes.Entry].self, from: $0) }
        XCTAssertNil(kept?["work/a.ics"])
    }

    func testGoneFileLeavesNoEntry() throws {
        let folder = tempFolder()
        try folder.put("work/big.bin", String(repeating: "x", count: Int(HubHashes.cached)))
        _ = scan(folder)
        HubFolder.remove(folder.file("tasks", "work/big.bin"))
        XCTAssertNil(scan(folder)["work/big.bin"])
        let url = folder.state.appendingPathComponent("hashes/tasks.json")
        let kept = try JSONDecoder().decode([String: HubHashes.Entry].self, from: Data(contentsOf: url))
        XCTAssertTrue(kept.isEmpty)
    }

    /// The count of what waits comes after the write, on the status, as the write no longer makes it itself
    func testWriteCountsWhatWaitsAfter() async throws {
        let folder = tempFolder()
        let seen = expectation(description: "pending 1 published")
        seen.assertForOverFulfill = false
        let engine = HubEngine(folder: folder, rules: [rule], url: nil, publish: { s in
            if s.pending == 1 { seen.fulfill() }
        })
        try await engine.write("tasks", "work/new.ics", Data("added".utf8))
        await fulfillment(of: [seen], timeout: 5)
        let waiting = await engine.pendingCount()
        XCTAssertEqual(waiting, 1)
    }

    /// The app's start sets the Hub: its count follows too, rather than holding the first writes behind it
    func testSetURLCountsAfter() async throws {
        let folder = tempFolder()
        try folder.put("work/a.ics", "made before the start")
        try folder.put("work/b.ics", "and another")
        let seen = expectation(description: "pending 2 published")
        seen.assertForOverFulfill = false
        let engine = HubEngine(folder: folder, rules: [rule], url: nil, publish: { s in
            if s.pending == 2 { seen.fulfill() }
        })
        await engine.setURL(URL(string: "http://127.0.0.1:9")!)
        await fulfillment(of: [seen], timeout: 5)
    }
}
