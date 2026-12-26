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

    private func info(_ url: URL) -> stat {
        var st = stat()
        XCTAssertEqual(stat(url.path, &st), 0)
        return st
    }

    private func setModified(_ url: URL, _ st: stat) {
        XCTAssertEqual(utimensat(AT_FDCWD, url.path, [st.st_atimespec, st.st_mtimespec], 0), 0)
    }

    /// An update from TestFlight: iOS touches every file of the container, which changes only their ctimes (#6046).
    /// Read is only the one that changed
    func testAnUpdateReadsOnlyWhatChanged() throws {
        let folder = tempFolder()
        let size = Int(HubHashes.cached)
        for n in 0..<4 { try folder.put("work/a.files/\(n).jpg", String(repeating: "\(n)", count: size)) }
        let real = scan(folder)
        for n in 0..<4 { try forge(folder, "work/a.files/\(n).jpg") }
        for n in 0..<4 {
            let url = folder.file("tasks", "work/a.files/\(n).jpg"), before = info(url)
            XCTAssertEqual(chmod(url.path, 0o600), 0)
            XCTAssertEqual(chmod(url.path, before.st_mode & 0o777), 0)
            XCTAssertEqual(setxattr(url.path, "sh.nightdrive.test", "x", 1, 0, 0), 0)
            let after = info(url)
            XCTAssertFalse(before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec &&
                           before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec, "the ctime didn't change")
        }
        try folder.put("work/a.files/3.jpg", String(repeating: "z", count: size))
        for _ in 0..<2 {        // the update's first opening, and the next
            let found = scan(folder)
            for n in 0..<3 { XCTAssertEqual(found["work/a.files/\(n).jpg"], "kept") }
            XCTAssertNotEqual(found["work/a.files/3.jpg"], "kept")
            XCTAssertNotEqual(found["work/a.files/3.jpg"], real["work/a.files/3.jpg"])
        }
    }

    /// Changed with its size and time as they were: written in place more than once, and written anew
    func testChangedWithTheSameSizeAndTimeIsRead() throws {
        let folder = tempFolder(), path = "work/a.files/photo.jpg", size = Int(HubHashes.cached)
        try folder.put(path, String(repeating: "a", count: size))
        let url = folder.file("tasks", path), first = info(url)
        _ = scan(folder)
        for letter in ["b", "c", "d"] {
            let f = try FileHandle(forWritingTo: url)
            try f.write(contentsOf: Data(letter.utf8))
            try f.close()
            setModified(url, first)
            let now = info(url)
            XCTAssertEqual(now.st_ino, first.st_ino)
            XCTAssertEqual(now.st_size, first.st_size)
            XCTAssertEqual(now.st_mtimespec.tv_nsec, first.st_mtimespec.tv_nsec)
            XCTAssertEqual(scan(folder)[path], HubFolder.hash(try Data(contentsOf: url)))
        }
        try folder.put(path, String(repeating: "e", count: size))
        setModified(url, first)
        XCTAssertEqual(scan(folder)[path], HubFolder.hash(try Data(contentsOf: url)))
    }

    /// The app ended mid-scan (no save at its end): what was read until then is kept, and so are the last scan's of the
    /// files it didn't come to
    func testAScanEndedMidwayKeepsWhatItRead() throws {
        let folder = tempFolder(), size = Int(HubHashes.cached)
        try folder.put("work/z.bin", String(repeating: "z", count: size))
        _ = scan(folder)
        try forge(folder, "work/z.bin")
        for n in 0..<3 { try folder.put("work/\(n).bin", String(repeating: "\(n)", count: size)) }
        let ended = HubHashes(folder, "tasks", saveEvery: Int64(2 * size))
        for n in 0..<3 { _ = ended.hash("work/\(n).bin", folder.file("tasks", "work/\(n).bin")) }
        for n in 0..<2 { try forge(folder, "work/\(n).bin") }
        let found = scan(folder)
        XCTAssertEqual(found["work/0.bin"], "kept")
        XCTAssertEqual(found["work/1.bin"], "kept")
        XCTAssertEqual(found["work/z.bin"], "kept")
        XCTAssertNotEqual(found["work/2.bin"], "kept")      // read after the last save: read again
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
