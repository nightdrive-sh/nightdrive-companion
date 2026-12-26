import Foundation
import XCTest

@testable import HubSync

/// Tasks in the app (Nightdrive #3401): a task file read and written without losing what the app doesn't know, the
/// page's JSON from the copy (TasksCopy), a task added and one ticked with the Hub out of reach that reach it once
/// it answers, and a task edited on two devices merged field by field through the sync.
final class TasksSyncTests: XCTestCase {
    static func vtodo(_ props: [String], uid: String = "t1", modified: String = "20261123T100000Z") -> String {
        (["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Nightdrive//Tasks//EN", "BEGIN:VTODO", "UID:\(uid)",
          "DTSTAMP:20261123T090000Z", "CREATED:20261123T090000Z", "LAST-MODIFIED:\(modified)"] + props +
         ["END:VTODO", "END:VCALENDAR"]).joined(separator: "\r\n") + "\r\n"
    }

    func sync(_ folder: HubFolder, _ hub: TestHub) async throws -> HubReport {
        var client = hub.client
        let info = try await client.info()
        client.server = info.server
        let newest = try await client.collections()
        return try await HubSync(hub: client, rule: TasksRule(device: folder.device), folder: folder)
            .run(server: info.server!, newest: newest["tasks"])
    }

    // MARK: The file

    func testUnknownFieldsStayAsTheyCame() throws {
        let text = Self.vtodo(["SUMMARY:Milk\\, bread", "X-NIGHTDRIVE-NUMBER:4210", "X-NIGHTDRIVE-SESSION:5f0c",
                               "RELATED-TO;RELTYPE=PARENT:p1", "CATEGORIES:Errands,bug",
                               "X-NIGHTDRIVE-DASHBOARD;X-ID=\"a;b\":https://example.com/x",
                               "BEGIN:VALARM", "ACTION:DISPLAY", "TRIGGER:-PT15M", "END:VALARM"])
        var t = try XCTUnwrap(VTodo(text))
        XCTAssertEqual(t.text, text)                                    // read and written: the same bytes
        XCTAssertEqual(t.get("SUMMARY"), "Milk, bread")
        XCTAssertEqual(t.line("X-NIGHTDRIVE-DASHBOARD")?.param("X-ID"), "a;b")
        t.set("SUMMARY", "Milk, bread\nand jam")
        t.touch()
        let again = try XCTUnwrap(VTodo(t.text))
        XCTAssertEqual(again.get("SUMMARY"), "Milk, bread\nand jam")
        for name in ["X-NIGHTDRIVE-NUMBER", "X-NIGHTDRIVE-SESSION", "RELATED-TO", "CATEGORIES", "X-NIGHTDRIVE-DASHBOARD"] {
            XCTAssertEqual(again.line(name), VTodo(text)!.line(name), name)
        }
        XCTAssertEqual(again.get("SEQUENCE"), "1")
        XCTAssertTrue(again.text.contains("TRIGGER:-PT15M"))
        XCTAssertNil(again.line("TRIGGER"))                             // the reminder's, not the task's own
    }

    func testLongLinesFoldAndComeBack() throws {
        var t = VTodo.new("x")
        let long = String(repeating: "Mökki ", count: 40)
        t.set("DESCRIPTION", long)
        XCTAssertTrue(t.text.split(separator: "\r\n").allSatisfy { $0.utf8.count <= 75 })
        XCTAssertEqual(VTodo(t.text)?.get("DESCRIPTION"), long)
    }

    // MARK: The page's JSON

    func testNeedsYouAndTheListsLook() throws {
        let folder = tempFolder("iPhone")
        try folder.put("home/displayname", "Home\n")
        try folder.put("home/icon", "rocket\n")
        try folder.put("home/color", "#C071EBFF\n")
        try folder.put("home/pinned", "2\n")
        try folder.put("home/place", "3\n")
        try folder.put("home/r.ics", Self.vtodo(["SUMMARY:Ready", "X-NIGHTDRIVE-SESSION:s-1", "X-NIGHTDRIVE-READY:20261202T100000Z",
                                                 "X-NIGHTDRIVE-WAITING:Which?", "X-NIGHTDRIVE-WAITING-AT:20261202T090000Z",
                                                 "X-NIGHTDRIVE-WAITING-BY:4100", "X-NIGHTDRIVE-PLAN-ACCEPTED:20261201T090000Z",
                                                 #"X-NIGHTDRIVE-STEPS:[{"text": "Update the Hub"\, "cmd": "nightdrive hub update"\, "done": ""}]"#], uid: "r"))
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        stamp.timeZone = TimeZone(identifier: "UTC")
        stamp.locale = Locale(identifier: "en_US_POSIX")
        try folder.put("home/d.ics", Self.vtodo(["SUMMARY:Done", "STATUS:COMPLETED", "COMPLETED:\(stamp.string(from: Date()))",
                                                 "X-NIGHTDRIVE-READY:20261202T100000Z"], uid: "d"))
        let got = TasksCopy(root: folder.files("tasks")).read()
        let home = try XCTUnwrap((got["lists"] as? [[String: Any]])?.first)
        XCTAssertEqual(home["icon"] as? String, "rocket")
        XCTAssertEqual(home["color"] as? String, "#c071eb")
        XCTAssertEqual(home["pinned"] as? Int, 2)
        XCTAssertEqual(home["place"] as? Int, 3)             // More's order (Nightdrive #4817)
        let tasks = got["tasks"] as! [[String: Any]]
        let r = try XCTUnwrap(tasks.first { $0["uid"] as? String == "r" })
        XCTAssertEqual(r["session"] as? String, "s-1")
        XCTAssertEqual(r["ready_at"] as? String, "20261202T100000Z")
        XCTAssertEqual(r["waiting"] as? String, "Which?")
        XCTAssertEqual(r["waiting_at"] as? String, "20261202T090000Z")
        XCTAssertEqual(r["waiting_by"] as? Int, 4100)
        XCTAssertEqual(r["plan_at"] as? String, "")
        XCTAssertEqual(r["accepted"] as? Bool, true)
        // the steps of the user's own its Done asks about (Nightdrive #4199, #4205)
        XCTAssertEqual(r["steps"] as? [[String: String]], [["text": "Update the Hub", "cmd": "nightdrive hub update", "done": ""]])
        let d = try XCTUnwrap(tasks.first { $0["uid"] as? String == "d" })
        XCTAssertEqual(d["ready_at"] as? String, "")                   // a done task waits for nothing
    }

    func testReadAndEditTheCopy() async throws {
        let folder = tempFolder("iPhone")
        try folder.put("home/displayname", "Home\n")
        try folder.put("home/a.ics", Self.vtodo(["SUMMARY:Effort", "DUE;VALUE=DATE:20261203", "X-NIGHTDRIVE-NUMBER:12",
                                                 "CATEGORIES:bug", "PRIORITY:1", "X-NIGHTDRIVE-WAITING:a test"], uid: "a"))
        try folder.put("home/b.ics", Self.vtodo(["SUMMARY:Inside", "RELATED-TO;RELTYPE=PARENT:a", "DUE:20261202T143000"],
                                                uid: "b"))
        let copy = TasksCopy(root: folder.files("tasks"))
        let got = copy.read()
        let home = try XCTUnwrap((got["lists"] as? [[String: Any]])?.first)
        XCTAssertEqual(home["id"] as? String, "home")
        XCTAssertEqual(home["name"] as? String, "Home")
        XCTAssertEqual(home["icon"] as? String, "")
        XCTAssertEqual(home["pinned"] as? Int, 0)
        XCTAssertEqual(home["place"] as? Int, 0)
        XCTAssertEqual(home["archived"] as? Bool, false)
        let tasks = got["tasks"] as! [[String: Any]]
        let a = try XCTUnwrap(tasks.first { $0["uid"] as? String == "a" })
        XCTAssertEqual(a["number"] as? Int, 12)
        XCTAssertEqual(a["kind"] as? String, "bug")
        XCTAssertEqual(a["priority"] as? String, "high")
        XCTAssertEqual(a["rank"] as? Int, 0)              // before the order in its due group (Nightdrive #4871)
        XCTAssertEqual(a["due"] as? String, "2026-12-03")
        XCTAssertEqual(a["inner"] as? [String: Int], ["open": 1, "done": 0])
        // Needs you's fields from the file (Nightdrive #4198): it waits, since its last change when no time was kept
        XCTAssertEqual(a["waiting"] as? String, "a test")
        XCTAssertEqual(a["waiting_at"] as? String, "20261123T100000Z")
        XCTAssertEqual(a["session"] as? String, "")
        XCTAssertEqual(a["ready_at"] as? String, "")
        XCTAssertEqual(a["accepted"] as? Bool, false)
        XCTAssertEqual(a["steps"] as? [[String: String]], [])
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: got))    // nulls as JSON's
        let version = got["version"] as! String
        XCTAssertEqual(copy.read(since: version)["same"] as? Bool, true)

        let write: TasksCopy.Write = { path, data, _ in try HubFolder.write(folder.file("tasks", path), data) }
        let added = try await copy.add(["title": "Buy coffee", "list": "home", "due": "2026-12-04T09:30", "kind": "idea"],
                                       write: write)["task"] as! [String: Any]
        XCTAssertTrue(added["number"] is NSNull)                       // a computer numbers it (#4072)
        XCTAssertEqual(added["due"] as? String, "2026-12-04T09:30")
        XCTAssertEqual(added["kind"] as? String, "idea")
        XCTAssertNotEqual(copy.read(since: version)["same"] as? Bool, true)

        let done = try await copy.edit(["uid": "a", "done": true, "title": "Effort, renamed", "due": NSNull()],
                                       write: write)["task"] as! [String: Any]
        XCTAssertEqual(done["done"] as? Bool, true)
        XCTAssertEqual(done["title"] as? String, "Effort, renamed")
        XCTAssertTrue(done["due"] is NSNull)
        let a2 = try XCTUnwrap(VTodo(folder.text("home/a.ics")!))
        XCTAssertNil(a2.line("X-NIGHTDRIVE-WAITING"))                  // done waits for nothing, as Tasks' close
        XCTAssertEqual(a2.get("X-NIGHTDRIVE-NUMBER"), "12")
        XCTAssertEqual(a2.get("PERCENT-COMPLETE"), "100")
        XCTAssertEqual(VTodo(folder.text("home/b.ics")!)?.get("STATUS"), "COMPLETED")     // the task inside too
        let undone = try await copy.edit(["uid": "a", "done": false], write: write)["task"] as! [String: Any]
        XCTAssertEqual(undone["done"] as? Bool, false)

        do {
            _ = try await copy.add(["title": "  ", "list": "home"], write: write)
            XCTFail("a task with no title")
        } catch {}
        do {
            _ = try await copy.add(["title": "x", "list": "../etc"], write: write)
            XCTFail("a list that isn't one")
        } catch {}
    }

    /// A task done by mistake and undone (#6034): all it was before is back, what it waited for and the task inside too
    func testUndoPutsBackWhatDoneTookAway() async throws {
        let folder = tempFolder("iPhone")
        let waits = ["X-NIGHTDRIVE-WAITING:a test", "X-NIGHTDRIVE-WAITING-AT:20261124T080000Z", "X-NIGHTDRIVE-WAITING-BY:7",
                     "X-NIGHTDRIVE-READY:20261124T090000Z", "X-NIGHTDRIVE-PLAN:20261124T070000Z"]
        try folder.put("home/a.ics", Self.vtodo(["SUMMARY:Effort", "STATUS:NEEDS-ACTION", "SEQUENCE:3"] + waits, uid: "a"))
        try folder.put("home/b.ics", Self.vtodo(["SUMMARY:Inside", "RELATED-TO;RELTYPE=PARENT:a",
                                                 "X-NIGHTDRIVE-WAITING:a choice"], uid: "b"))
        try folder.put("home/c.ics", Self.vtodo(["SUMMARY:Done before", "STATUS:COMPLETED", "RELATED-TO;RELTYPE=PARENT:a"],
                                                uid: "c"))
        let before = VTodo(folder.text("home/a.ics")!)!, c = folder.text("home/c.ics")
        let copy = TasksCopy(root: folder.files("tasks"))
        let write: TasksCopy.Write = { path, data, _ in try HubFolder.write(folder.file("tasks", path), data) }
        let undo = try await copy.edit(["uid": "a", "done": true], write: write)["undo"] as! [String]
        XCTAssertEqual(copy.one("a")?["waiting"] as? String, "")
        XCTAssertEqual(copy.one("b")?["done"] as? Bool, true)

        let body = try JSONSerialization.data(withJSONObject: ["sids": undo])
        XCTAssertTrue(TasksCopy.ownUndo(body))
        let got = try await copy.undo(["sids": undo], write: write)
        XCTAssertEqual(got["undone"] as? Int, 1)
        let a = try XCTUnwrap(VTodo(folder.text("home/a.ics")!))
        XCTAssertEqual(TaskMerge.fields(a).values, TaskMerge.fields(before).values)
        XCTAssertEqual(a.get("SEQUENCE"), "5")                          // after the done's: the newest of the three
        XCTAssertEqual(copy.one("a")?["waiting"] as? String, "a test")
        XCTAssertEqual(copy.one("a")?["done"] as? Bool, false)
        XCTAssertEqual(copy.one("b")?["done"] as? Bool, false)
        XCTAssertEqual(copy.one("b")?["waiting"] as? String, "a choice")
        XCTAssertEqual(folder.text("home/c.ics"), c)

        do {
            _ = try await copy.undo(["sids": undo], write: write)
            XCTFail("undone twice")
        } catch is TasksCopy.Problem {}
        // The computer's ids, or a body that isn't one, go on to the computer
        for other in [#"{"sids":["18a3f"]}"#, #"{"sids":["18a3f","app-1"]}"#, #"{"sids":[]}"#, "x"] {
            XCTAssertFalse(TasksCopy.ownUndo(Data(other.utf8)), other)
        }
        XCTAssertFalse(TasksCopy.ownUndo(nil))
    }

    /// Changed since the edit: another field's change stays; the same field's, or a file gone, and nothing is written
    func testUndoKeepsWhatChangedSince() async throws {
        let folder = tempFolder("iPhone")
        try folder.put("home/a.ics", Self.vtodo(["SUMMARY:Milk", "X-NIGHTDRIVE-WAITING:a test"], uid: "a"))
        try folder.put("home/b.ics", Self.vtodo(["SUMMARY:Inside", "RELATED-TO;RELTYPE=PARENT:a"], uid: "b"))
        let copy = TasksCopy(root: folder.files("tasks"))
        let write: TasksCopy.Write = { path, data, _ in try HubFolder.write(folder.file("tasks", path), data) }
        var undo = try await copy.edit(["uid": "a", "done": true], write: write)["undo"] as! [String]
        var t = VTodo(folder.text("home/a.ics")!)!
        t.set("SUMMARY", "Oat milk")
        try folder.put("home/a.ics", t.text)
        _ = try await copy.undo(["sids": undo], write: write)
        XCTAssertEqual(copy.one("a")?["title"] as? String, "Oat milk")
        XCTAssertEqual(copy.one("a")?["waiting"] as? String, "a test")
        XCTAssertEqual(copy.one("a")?["done"] as? Bool, false)
        XCTAssertEqual(copy.one("a")?["note"] as? String, "")

        undo = try await copy.edit(["uid": "a", "title": "Rye milk"], write: write)["undo"] as! [String]
        _ = try await copy.edit(["uid": "a", "title": "Soy milk"], write: write)
        do {
            _ = try await copy.undo(["sids": undo], write: write)
            XCTFail("written over a later title")
        } catch is TasksCopy.Problem {}
        XCTAssertEqual(copy.one("a")?["title"] as? String, "Soy milk")

        undo = try await copy.edit(["uid": "a", "done": true], write: write)["undo"] as! [String]
        HubFolder.remove(folder.file("tasks", "home/b.ics"))            // the task inside deleted elsewhere
        do {
            _ = try await copy.undo(["sids": undo], write: write)
            XCTFail("a deleted task brought back")
        } catch is TasksCopy.Problem {}
        XCTAssertNil(folder.text("home/b.ics"))
        XCTAssertEqual(copy.one("a")?["done"] as? Bool, true)
    }

    /// The done reached the Hub before its undo: the undo reaches it too, and a computer has what the task waited for
    func testUndoReachesTheHub() async throws {
        let hub = try TestHub()
        _ = try await hub.put("home/a.ics", Self.vtodo(["SUMMARY:Gate", "X-NIGHTDRIVE-WAITING:a test"], uid: "a"), base: 0)
        let phone = tempFolder("iPhone")
        let engine = HubEngine(folder: phone, rules: [TasksRule(device: "iPhone")], url: hub.url, publish: { _ in })
        _ = await engine.sync()
        let copy = TasksCopy(root: phone.files("tasks"))
        let write: TasksCopy.Write = { path, data, base in try await engine.write("tasks", path, data, base: base) }
        let undo = try await copy.edit(["uid": "a", "done": true], write: write)["undo"] as! [String]
        _ = await engine.sync()
        let done = try await hub.text("home/a.ics")
        XCTAssertEqual(VTodo(done ?? "")?.get("STATUS"), "COMPLETED")
        _ = try await copy.undo(["sids": undo], write: write)
        let s = await engine.sync()
        XCTAssertEqual(s.pending, 0)
        let onHub = try await hub.text("home/a.ics")
        let back = try XCTUnwrap(VTodo(onHub ?? ""))
        XCTAssertFalse(TasksCopy.isDone(back))
        XCTAssertEqual(back.get("X-NIGHTDRIVE-WAITING"), "a test")
    }

    /// The tier a task sorts in, as Tasks' order.rank (#4896): its priority's, or where a move on the desktop put it
    func testRankByPriorityOrWhereAMovePutIt() throws {
        let folder = tempFolder("iPhone")
        try folder.put("home/displayname", "Home\n")
        let cases = ["h": ["PRIORITY:4"], "n": ["PRIORITY:5"], "none": [], "l": ["PRIORITY:9"],
                     "p": ["PRIORITY:9", "X-NIGHTDRIVE-PLACED:high"], "q": ["PRIORITY:1", "X-NIGHTDRIVE-PLACED:Low"],
                     "odd": ["PRIORITY:9", "X-NIGHTDRIVE-PLACED:soon"]]
        for (uid, props) in cases { try folder.put("home/\(uid).ics", Self.vtodo(["SUMMARY:\(uid)"] + props, uid: uid)) }
        let tasks = TasksCopy(root: folder.files("tasks")).read()["tasks"] as! [[String: Any]]
        let rank = Dictionary(uniqueKeysWithValues: tasks.map { ($0["uid"] as! String, $0["rank"] as? Int) })
        XCTAssertEqual(rank, ["h": 0, "n": 1, "none": 1, "l": 2, "p": 0, "q": 2, "odd": 2])
    }

    /// Tasks' quick tasks' folder (Nightdrive #4506): synced like a list's, but no list here, its tasks in none
    func testTheQuickFolderIsNoList() async throws {
        let folder = tempFolder("iPhone")
        try folder.put("home/a.ics", Self.vtodo(["SUMMARY:Effort"], uid: "a"))
        try folder.put("quick-tasks/quick", "")
        try folder.put("quick-tasks/displayname", "Quick tasks\n")
        try folder.put("quick-tasks/q.ics", Self.vtodo(["SUMMARY:Anna: the offer"], uid: "q"))
        let copy = TasksCopy(root: folder.files("tasks"))
        let got = copy.read()
        XCTAssertEqual((got["lists"] as? [[String: Any]])?.map { $0["id"] as? String }, ["home"])
        XCTAssertEqual((got["tasks"] as? [[String: Any]])?.map { $0["uid"] as? String }, ["a"])
        XCTAssertNil(copy.one("q"))
        XCTAssertTrue(TasksRule().accept("quick-tasks/quick"))        // the Hub carries it all the same
        let write: TasksCopy.Write = { path, data, _ in try HubFolder.write(folder.file("tasks", path), data) }
        do {
            _ = try await copy.add(["title": "x", "list": "quick-tasks"], write: write)
            XCTFail("the quick tasks' folder is no list")
        } catch {}
    }

    /// A new task's picture (Nightdrive #4416): into its `.files` folder, a name taken getting " 2", not a picture refused
    func testAPictureIntoTheTasksFilesFolder() async throws {
        let folder = tempFolder("iPhone")
        try folder.put("home/displayname", "Home\n")
        try folder.put("home/a.ics", Self.vtodo(["SUMMARY:Gate"], uid: "a"))
        let copy = TasksCopy(root: folder.files("tasks"))
        let write: TasksCopy.Write = { path, data, _ in try HubFolder.write(folder.file("tasks", path), data) }
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let body: [String: Any] = ["uid": "a", "name": "../.image.png", "data": png.base64EncodedString()]
        let got = try await copy.attach(body, write: write)
        XCTAssertEqual(got["name"] as? String, "image.png")
        XCTAssertEqual((got["task"] as? [String: Any])?["uid"] as? String, "a")
        let second = try await copy.attach(body, write: write)
        XCTAssertEqual(second["name"] as? String, "image 2.png")
        XCTAssertEqual(HubFolder.read(folder.file("tasks", "home/a.files/image.png")), png)
        XCTAssertNotNil(HubFolder.read(folder.file("tasks", "home/a.files/image 2.png")))
        XCTAssertEqual((copy.read()["tasks"] as! [[String: Any]]).count, 1)       // the folder is no task
        for bad: [String: Any] in [["uid": "a", "name": "notes.txt", "data": png.base64EncodedString()],
                                   ["uid": "a", "name": "a.png", "data": "not base64!"],
                                   ["uid": "nope", "name": "a.png", "data": png.base64EncodedString()]] {
            do {
                _ = try await copy.attach(bad, write: write)
                XCTFail("refused: \(bad)")
            } catch {}
        }
    }

    // MARK: Through the Hub

    /// The task's done-when on the phone's side: no network, a task added and another ticked; the Hub back, both there
    func testAddAndDoneOfflineReachTheHub() async throws {
        let hub = try TestHub()
        _ = try await hub.put("home/displayname", "Home\n", base: 0)
        _ = try await hub.put("home/a.ics", Self.vtodo(["SUMMARY:Pay the bill", "X-NIGHTDRIVE-NUMBER:7"], uid: "a"), base: 0)
        let phone = tempFolder("iPhone")
        let engine = HubEngine(folder: phone, rules: [TasksRule(device: "iPhone")], url: hub.url, publish: { _ in })
        _ = await engine.sync()
        let copy = TasksCopy(root: phone.files("tasks"))
        XCTAssertEqual((copy.read()["tasks"] as! [[String: Any]]).count, 1)

        hub.stop()
        let write: TasksCopy.Write = { path, data, base in try await engine.write("tasks", path, data, base: base) }
        let new = try await copy.add(["title": "Buy coffee", "list": "home"], write: write)["task"] as! [String: Any]
        _ = try await copy.edit(["uid": "a", "done": true], write: write)
        var s = await engine.sync()
        XCTAssertEqual(s.reach, .unreachable)
        XCTAssertEqual(s.pending, 2)

        try hub.start()
        s = await engine.sync()
        XCTAssertEqual(s.pending, 0)
        let a = try await hub.text("home/a.ics")
        XCTAssertEqual(VTodo(a ?? "")?.get("STATUS"), "COMPLETED")
        let made = try await hub.text("home/\(TasksCopy.fileName(new["uid"] as! String))")
        XCTAssertEqual(VTodo(made ?? "")?.get("SUMMARY"), "Buy coffee")
        XCTAssertNil(VTodo(made ?? "")?.line("X-NIGHTDRIVE-NUMBER"))

        // A picture attached to it offline reaches the Hub beside it (Nightdrive #4416)
        hub.stop()
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        let pic = try await copy.attach(["uid": new["uid"]!, "name": "Picture.png", "data": png.base64EncodedString()],
                                        write: write)
        XCTAssertEqual(pic["name"] as? String, "Picture.png")
        try hub.start()
        s = await engine.sync()
        XCTAssertEqual(s.pending, 0)
        let stem = TasksCopy.fileName(new["uid"] as! String).dropLast(4)
        let onHub = try await hub.get("home/\(stem).files/Picture.png")
        XCTAssertEqual(onHub.body, png)
    }

    /// Edited on a computer and on the phone before they synced: both edits stay
    func testEditedOnTwoDevicesMerges() async throws {
        let hub = try TestHub()
        let laptop = tempFolder("laptop"), phone = tempFolder("iPhone")
        try laptop.put("home/a.ics", Self.vtodo(["SUMMARY:Buy milk", "DUE;VALUE=DATE:20261201"], uid: "a",
                                                modified: "20261123T080000Z"))
        _ = try await sync(laptop, hub)
        _ = try await sync(phone, hub)

        try laptop.put("home/a.ics", Self.vtodo(["SUMMARY:Buy oat milk", "DUE;VALUE=DATE:20261201"], uid: "a",
                                                modified: "20261123T100000Z"))
        _ = try await sync(laptop, hub)
        let write: TasksCopy.Write = { path, data, _ in try HubFolder.write(phone.file("tasks", path), data) }
        _ = try await TasksCopy(root: phone.files("tasks")).edit(["uid": "a", "due": "2026-12-05"], write: write)
        let r = try await sync(phone, hub)
        XCTAssertEqual(r.keptBoth, [])
        let merged = try XCTUnwrap(VTodo(phone.text("home/a.ics")!))
        XCTAssertEqual(merged.get("SUMMARY"), "Buy oat milk")
        XCTAssertEqual(merged.get("DUE"), "20261205")
        XCTAssertEqual(merged.get("DESCRIPTION"), "")                  // different fields: nothing lost, no note
        let onHub = try await hub.text("home/a.ics")
        XCTAssertEqual(onHub, phone.text("home/a.ics"))
    }

    /// A task edited on the phone while the sync brings a computer's edit of it, between the edit's read and its write
    /// (#4780): the write merges the two, as the sync would, rather than put the phone's over what was just agreed on,
    /// which the push then sent as a plain edit and the computer's change was gone
    func testAnEditMeetingTheSyncMerges() async throws {
        let hub = try TestHub()
        let laptop = tempFolder("laptop"), phone = tempFolder("iPhone")
        try laptop.put("home/a.ics", Self.vtodo(["SUMMARY:Buy milk", "DUE;VALUE=DATE:20261201"], uid: "a",
                                                modified: "20261123T080000Z"))
        _ = try await sync(laptop, hub)
        let engine = HubEngine(folder: phone, rules: [TasksRule(device: "iPhone")], url: hub.url, publish: { _ in })
        _ = await engine.sync()

        try laptop.put("home/a.ics", Self.vtodo(["SUMMARY:Buy oat milk", "DUE;VALUE=DATE:20261201"], uid: "a",
                                                modified: "20261123T100000Z"))
        _ = try await sync(laptop, hub)
        let write: TasksCopy.Write = { path, data, base in
            _ = await engine.sync()     // the sync's turn after the read: the laptop's edit comes in and is agreed on
            try await engine.write("tasks", path, data, base: base)
        }
        _ = try await TasksCopy(root: phone.files("tasks")).edit(["uid": "a", "due": "2026-12-05"], write: write)
        let here = try XCTUnwrap(VTodo(phone.text("home/a.ics")!))
        XCTAssertEqual(here.get("SUMMARY"), "Buy oat milk", "the computer's edit was written over")
        XCTAssertEqual(here.get("DUE"), "20261205")

        let s = await engine.sync()
        XCTAssertEqual(s.pending, 0)
        let sent = try await hub.text("home/a.ics")
        let onHub = try XCTUnwrap(VTodo(sent ?? ""))
        XCTAssertEqual(onHub.get("SUMMARY"), "Buy oat milk")
        XCTAssertEqual(onHub.get("DUE"), "20261205")
    }

    /// A file the rule can't merge that changed since it was read isn't written over: 409, for the page to try again
    func testAWriteOverAChangeItCantMergeIsRefused() async throws {
        let phone = tempFolder("iPhone")
        let engine = HubEngine(folder: phone, rules: [TasksRule(device: "iPhone")], url: nil, publish: { _ in })
        let path = "home/a.files/Picture.png"
        try await engine.write("tasks", path, Data("first".utf8))
        try await engine.write("tasks", path, Data("second".utf8), base: Data("first".utf8))
        do {
            try await engine.write("tasks", path, Data("mine".utf8), base: Data("first".utf8))
            XCTFail("written over a change")
        } catch HubProblem.hub(let status, let code, _) {
            XCTAssertEqual(status, 409)
            XCTAssertEqual(code, "changed")
        }
        XCTAssertEqual(phone.text(path), "second")
    }

    /// No agreed version (both made the same file before they ever synced): the Hub's stays, the phone's is a task of
    /// its own beside it, titled with the device, with no number
    func testNoBaseKeepsBothAsTasks() async throws {
        let hub = try TestHub()
        _ = try await hub.put("home/a.ics", Self.vtodo(["SUMMARY:Hub's", "X-NIGHTDRIVE-NUMBER:9"], uid: "a"), base: 0)
        let phone = tempFolder("iPhone")
        try phone.put("home/a.ics", Self.vtodo(["SUMMARY:Phone's", "X-NIGHTDRIVE-NUMBER:9"], uid: "a"))
        let r = try await sync(phone, hub)
        XCTAssertEqual(r.keptBoth, ["home/a.ics"])
        XCTAssertEqual(VTodo(phone.text("home/a.ics")!)?.get("SUMMARY"), "Hub's")
        let names = try FileManager.default.contentsOfDirectory(atPath: phone.files("tasks").appendingPathComponent("home").path)
        let copyName = try XCTUnwrap(names.first { $0 != "a.ics" })
        let copy = try XCTUnwrap(VTodo(phone.text("home/\(copyName)")!))
        XCTAssertEqual(copy.get("SUMMARY"), "Phone's (iPhone)")
        XCTAssertNil(copy.line("X-NIGHTDRIVE-NUMBER"))
        XCTAssertNotEqual(copy.get("UID"), "a")
        let sent = try await hub.text("home/\(copyName)")
        XCTAssertEqual(sent, phone.text("home/\(copyName)"))
    }
}
