import Foundation
import XCTest

@testable import HubSync

/// A long sync, as a phone's first copy of the Inbox is (Nightdrive #4380: "Not yet · 524 changes waiting" for minutes,
/// Sync now doing nothing): the waiting count is only what changed here, the status says a sync runs and how far it
/// is, and a sync whose Hub stops answering ends as out of reach within the timeout and goes on once it is back.
final class LongSyncTests: XCTestCase {
    let rule = TasksRule()
    static let count = 240

    /// The Hub with `count` tasks from another device, more than a few manifest saves' worth (HubSync.saveEvery)
    func seeded() async throws -> TestHub {
        let hub = try TestHub()
        // One client: hub.put's own each time is a session of its own, whose connections stay open past the Hub's 64
        let laptop = hub.client
        for i in 0..<Self.count {
            let d = Data("task \(i)".utf8)
            _ = try await laptop.put("tasks", "work/\(i).ics", d, base: 0, hash: HubFolder.hash(d))
        }
        return hub
    }

    /// Pending counts only edits made here: none after a fresh copy from the Hub, also as counted half way through it
    /// (what the app shows while the sync runs, and what was left when iOS stopped the app mid-page), and none for a
    /// file left as it was through a fresh start
    func testPendingIsOnlyWhatChangedHere() async throws {
        let hub = try await seeded()
        let phone = tempFolder("iPhone")
        let halfway = Box<Int?>(nil)
        let rule = rule
        let engine = HubEngine(folder: phone, rules: [rule], url: hub.url, observe: { done in
            if done == 150 { halfway.value = HubSync.pending(rule, in: phone) }
        }, publish: { _ in })
        let s = await engine.sync()
        XCTAssertEqual(s.reach, .reachable)
        XCTAssertNil(s.problem)
        XCTAssertEqual(s.pending, 0)
        XCTAssertEqual(phone.text("work/7.ics"), "task 7")
        // Before, the manifest was saved at the page's end only: 150 fetched files counted as changes made here
        let mid = try XCTUnwrap(halfway.value)
        XCTAssertLessThanOrEqual(mid, HubSync.saveEvery)

        try phone.put("work/7.ics", "edited on the phone")
        try phone.put("work/new.ics", "added on the phone")
        var waiting = await engine.pendingCount()
        XCTAssertEqual(waiting, 2)

        // A fresh start (another Hub's id, a Hub put back) empties the manifest until its sync is through: the files
        // as they were agreed before aren't changes made here
        var man = HubManifest.load(phone, "tasks")
        _ = man.start(server: "another", newest: nil)
        try man.save(phone, "tasks")
        waiting = await engine.pendingCount()
        XCTAssertEqual(waiting, 2)
    }

    /// The status says a sync runs, and how far it is, while it runs; not once it is over
    func testStatusSaysSyncing() async throws {
        let hub = try await seeded()
        let seen = Box<[HubStatus]>([])
        // A little slower than on a phone's network would be needed for the ticker (HubEngine.progressEvery) to see it
        let engine = HubEngine(folder: tempFolder("iPhone"), rules: [rule], url: hub.url,
                               observe: { _ in usleep(3000) }, publish: { s in seen.value.append(s) })
        let s = await engine.sync()
        XCTAssertFalse(s.syncing)
        XCTAssertEqual(s.reach, .reachable)
        XCTAssertEqual(s.done, Self.count)
        XCTAssertEqual(s.total, Self.count)
        let all = seen.value
        XCTAssertEqual(all.first?.syncing, true)
        XCTAssertEqual(all.last?.syncing, false)
        let mid = all.filter { $0.syncing && $0.done > 0 && $0.done < $0.total }
        XCTAssertFalse(mid.isEmpty, "no progress while it ran")
        XCTAssertTrue(mid.allSatisfy { $0.total == Self.count })     // the total right from the first page
        // Which collection it is at, while it pulls: the page holds what it shows of that one (Nightdrive #5239)
        XCTAssertTrue(mid.allSatisfy { $0.collection == "tasks" })
        XCTAssertNil(s.collection)
        XCTAssertNil(all.last?.collection)
    }

    /// The Hub stops answering half way (its requests taken, never answered): the sync ends as out of reach within
    /// the requests' timeout, not later, and the next one, with the Hub back, finishes the copy
    func testHubGoneMidSyncIsOutOfReachThenRecovers() async throws {
        let hub = try await seeded()
        let pid = try XCTUnwrap(hub.pid)
        defer { TestHub.resume(pid) }
        let phone = tempFolder("iPhone")
        let timeout: TimeInterval = 2
        let paused = Box(false)
        let engine = HubEngine(folder: phone, rules: [rule], url: hub.url, timeout: timeout, observe: { done in
            // Once: each sync counts its steps from 0
            if done == 100 && !paused.value {
                paused.value = true
                TestHub.pause(pid)
            }
        }, publish: { _ in })
        let start = Date()
        var s = await engine.sync()
        XCTAssertEqual(s.reach, .unreachable)
        XCTAssertFalse(s.syncing)
        XCTAssertLessThan(Date().timeIntervalSince(start), timeout + 4)
        XCTAssertLessThanOrEqual(s.pending, HubSync.saveEvery)      // as saved when it broke off: only fetched files

        TestHub.resume(pid)
        s = await engine.sync()
        XCTAssertEqual(s.reach, .reachable)
        XCTAssertNil(s.problem)
        XCTAssertEqual(s.pending, 0)
        for i in [0, 99, 100, Self.count - 1] { XCTAssertEqual(phone.text("work/\(i).ics"), "task \(i)") }
    }

    /// The network going away mid-sync (NWPathMonitor, HubService) stops it at once as "No network", rather than after
    /// its hanging request's timeout; the network back, a sync goes through
    func testNetworkGoneStopsTheSync() async throws {
        let hub = try await seeded()
        let pid = try XCTUnwrap(hub.pid)
        defer { TestHub.resume(pid) }
        let paused = Box(false)
        let engine = HubEngine(folder: tempFolder("iPhone"), rules: [rule], url: hub.url, observe: { done in
            if done == 100 && !paused.value {
                TestHub.pause(pid)
                paused.value = true
            }
        }, publish: { _ in })
        await engine.networkChanged(available: true, signature: "satisfied en0")     // where things stand: nothing
        let running = Task { await engine.sync() }
        try await SyncTests.until { paused.value }
        try await Task.sleep(nanoseconds: 300_000_000)      // its next request on its way, never answered

        let start = Date()
        await engine.networkChanged(available: false, signature: "unsatisfied ")
        var s = await running.value
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)       // the timeout is 30 s
        XCTAssertEqual(s.reach, .unreachable)
        XCTAssertEqual(s.problem, "No network")

        TestHub.resume(pid)
        await engine.networkChanged(available: true, signature: "satisfied en0")
        s = await engine.sync()
        XCTAssertEqual(s.reach, .reachable)
        XCTAssertNil(s.problem)
        XCTAssertEqual(s.pending, 0)
    }
}

/// A value the sync's threads and the test share
final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    var value: T {
        get { lock.withLock { v } }
        set { lock.withLock { v = newValue } }
    }
}
