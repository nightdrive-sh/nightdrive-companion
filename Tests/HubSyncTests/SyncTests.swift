import Foundation
import XCTest

@testable import HubSync

/// The app's sync against a real Hub: the copy, the queue of changes made without the Hub, deletions, conflicts, a
/// new Hub and the live loop. Two devices are two copies (HubFolder) syncing with one Hub.
final class SyncTests: XCTestCase {
    let rule = TasksRule()

    @discardableResult
    func sync(_ folder: HubFolder, _ hub: TestHub, allowDeletes: Bool = false) async throws -> HubReport {
        var client = hub.client
        let info = try await client.info()
        client.server = info.server
        let newest = try await client.collections()
        return try await HubSync(hub: client, rule: rule, folder: folder, allowDeletes: allowDeletes)
            .run(server: info.server!, newest: newest["tasks"])
    }

    func testCopyBothWays() async throws {
        let hub = try TestHub()
        _ = try await hub.put("work/a.ics", "from the laptop", base: 0)
        let ipad = tempFolder()
        var r = try await sync(ipad, hub)
        XCTAssertTrue(r.fresh)
        XCTAssertEqual(r.fetched, 1)
        XCTAssertEqual(ipad.text("work/a.ics"), "from the laptop")

        try ipad.put("work/b.ics", "from the iPad")
        try ipad.put("work/a.ics", "edited on the iPad")
        try ipad.put("work/.b.ics.tmp", "half written")         // hidden: never sent
        try ipad.put("stray.txt", "not a list's")               // not Tasks': never sent
        r = try await sync(ipad, hub)
        XCTAssertEqual(r.sent, 2)
        let a = try await hub.text("work/a.ics"), b = try await hub.text("work/b.ics")
        XCTAssertEqual(a, "edited on the iPad")
        XCTAssertEqual(b, "from the iPad")
        let stray = try await hub.get("stray.txt")
        XCTAssertEqual(stray.version, 0)

        // Nothing changed: nothing sent, nothing fetched
        r = try await sync(ipad, hub)
        XCTAssertEqual(r.sent + r.fetched, 0)
    }

    /// The task's done-when: the Hub out of reach → the change waits in the copy → the Hub back → the change is there
    func testQueueWhileOffline() async throws {
        let hub = try TestHub()
        let ipad = tempFolder()
        let engine = HubEngine(folder: ipad, rules: [rule], url: hub.url, publish: { _ in })
        var s = await engine.sync()
        XCTAssertEqual(s.reach, .reachable)

        hub.stop()
        try await engine.write("tasks", "work/new.ics", Data("added offline".utf8))
        s = await engine.sync()
        XCTAssertEqual(s.reach, .unreachable)
        XCTAssertEqual(s.pending, 1)
        await engine.remove("tasks", "work/new.ics")
        try await engine.write("tasks", "work/new.ics", Data("added offline, then edited".utf8))
        let waiting = await engine.pendingCount()
        XCTAssertEqual(waiting, 1)

        try hub.start()
        s = await engine.sync()
        XCTAssertEqual(s.reach, .reachable)
        XCTAssertNil(s.problem)
        XCTAssertEqual(s.pending, 0)
        let text = try await hub.text("work/new.ics")
        XCTAssertEqual(text, "added offline, then edited")
    }

    func testDeletions() async throws {
        let hub = try TestHub()
        let ipad = tempFolder(), phone = tempFolder("iPhone")
        try ipad.put("work/a.ics", "a")
        try ipad.put("work/b.ics", "b")
        try await sync(ipad, hub)
        try await sync(phone, hub)
        XCTAssertEqual(phone.text("work/b.ics"), "b")

        // Deleted on the iPad: a tombstone; the phone puts its copy away, not unlinked
        HubFolder.remove(ipad.file("tasks", "work/a.ics"))
        var r = try await sync(ipad, hub)
        XCTAssertEqual(r.deletedThere, 1)
        r = try await sync(phone, hub)
        XCTAssertEqual(r.deletedHere, 1)
        XCTAssertNil(phone.text("work/a.ics"))
        XCTAssertEqual(HubFolder.read(HubFolder.join(phone.kept("trash", "tasks"), "work/a.ics")), Data("a".utf8))

        // A deletion never wins over an edit: deleted on the iPad, edited on the phone first
        try phone.put("work/b.ics", "b edited")
        try await sync(phone, hub)
        HubFolder.remove(ipad.file("tasks", "work/b.ics"))
        r = try await sync(ipad, hub)
        XCTAssertEqual(ipad.text("work/b.ics"), "b edited")
        let b = try await hub.text("work/b.ics")
        XCTAssertEqual(b, "b edited")

        // A file missing on the Hub (a new copy elsewhere never had it) deletes nothing here
        try ipad.put("work/c.ics", "only here")
        try await sync(ipad, hub)
        XCTAssertEqual(ipad.text("work/c.ics"), "only here")
    }

    func testConflictKeepsBoth() async throws {
        let hub = try TestHub()
        let ipad = tempFolder(), phone = tempFolder("iPhone")
        try ipad.put("work/a.ics", "base")
        try await sync(ipad, hub)
        try await sync(phone, hub)
        try phone.put("work/a.ics", "phone's")
        try await sync(phone, hub)
        try ipad.put("work/a.ics", "iPad's")
        let r = try await sync(ipad, hub)
        // Not tasks (no VTODO), so no merge: the Hub's stays in place and the iPad's is kept aside (TasksSyncTests
        // has the merge of real tasks)
        XCTAssertEqual(r.keptBoth, ["work/a.ics"])
        XCTAssertEqual(ipad.text("work/a.ics"), "phone's")
        let kept = try FileManager.default.contentsOfDirectory(
            atPath: ipad.kept("conflicts", "tasks").appendingPathComponent("work").path)
        XCTAssertEqual(kept.count, 1)
        XCTAssertTrue(kept[0].hasPrefix("a.ics (iPad "), kept[0])
        // The agreed version is kept as a merge's base
        XCTAssertEqual(HubBases(ipad, "tasks", wanted: { _ in true }).get("work/a.ics", hash: HubFolder.hash(Data("phone's".utf8))),
                       Data("phone's".utf8))
    }

    func testNewHubDeletesNothing() async throws {
        let old = try TestHub()
        let ipad = tempFolder()
        try ipad.put("work/a.ics", "a")
        try ipad.put("work/b.ics", "b")
        try await sync(ipad, old)

        // The Hub lost and a new, empty one at another address (another id): the copy fills it, nothing deleted
        let new = try TestHub()
        _ = try await new.put("work/c.ics", "from another device", base: 0)
        let r = try await sync(ipad, new)
        XCTAssertTrue(r.fresh)
        XCTAssertEqual(r.sent, 2)
        XCTAssertEqual(ipad.text("work/c.ics"), "from another device")
        let a = try await new.text("work/a.ics")
        XCTAssertEqual(a, "a")
    }

    func testManyDeletionsHeld() async throws {
        let hub = try TestHub()
        let ipad = tempFolder()
        for i in 0..<30 { try ipad.put("work/\(i).ics", "\(i)") }
        try await sync(ipad, hub)
        HubFolder.remove(ipad.files("tasks").appendingPathComponent("work"))
        try ipad.put("work/0.ics", "0")
        var r = try await sync(ipad, hub)
        XCTAssertEqual(r.heldDeletes, 29)
        XCTAssertEqual(r.deletedThere, 0)
        r = try await sync(ipad, hub, allowDeletes: true)
        XCTAssertEqual(r.deletedThere, 29)
    }

    func testRefusedNames() async throws {
        let hub = try TestHub()
        let engine = HubEngine(folder: tempFolder(), rules: [rule], url: hub.url, publish: { _ in })
        for bad in ["work/.hidden.ics", "a.ics", "work/Cafe\u{301}.ics", "../x/y.ics"] {
            do {
                try await engine.write("tasks", bad, Data("x".utf8))
                XCTFail("took \(bad)")
            } catch {}
        }
        try await engine.write("tasks", "My list/Café.ics", Data("ok".utf8))
        let s = await engine.sync()
        XCTAssertNil(s.problem)
        let text = try await hub.text("My list/Café.ics")
        XCTAssertEqual(text, "ok")
    }

    /// Open in the app: another device's change arrives within a second or two, through the waiting request
    func testLiveHearsAnotherDevice() async throws {
        let hub = try TestHub()
        let ipad = tempFolder()
        let engine = HubEngine(folder: ipad, rules: [rule], url: hub.url, publish: { _ in })
        let live = Task { await engine.live() }
        defer { live.cancel() }
        try await Self.until { await engine.status.lastSync != nil }

        _ = try await hub.put("work/x.ics", "from the laptop", base: 0)
        try await Self.until { ipad.text("work/x.ics") == "from the laptop" }

        // And a change here goes at once, cutting the wait short
        try await engine.write("tasks", "work/y.ics", Data("from the iPad".utf8))
        try await Self.until { (try? await hub.text("work/y.ics")) == "from the iPad" }
    }

    static func until(_ seconds: Double = 5, _ ok: () async -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if await ok() { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("not within \(seconds) s")
    }
}
