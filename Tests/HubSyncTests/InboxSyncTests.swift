import Foundation
import XCTest

@testable import HubSync

/// Inbox in the app (Nightdrive #4246): InboxMerge against the Hub's shared cases (tests/cases/inbox_merge.json, which
/// Nightdrive's hub_merge_cases_test runs too), the page's JSON from the copy (InboxCopy), marks that keep their first
/// time and never touch `updated`, a file's ranges; and through a real Hub between two devices the scenarios of
/// Nightdrive's config/hub/lib/inbox_sync_test.py.
final class InboxSyncTests: XCTestCase {
    static let m1 = "20261202-120000-aaaa"
    static let read = "2026-12-02T13:00:00+02:00"

    /// A message.json as store.create writes it
    static func message(_ id: String = m1, title: String = "Build done", host: String = "laptop",
                        files: [String] = [], actions: String = "[]", extra: String = "") -> String {
        let att = files.map { "  {\n   \"name\": \"\($0)\",\n   \"type\": \"image/png\",\n   \"size\": 4\n  }" }
        return """
        {
         "v": 1,
         "id": "\(id)",
         "title": "\(title)",
         "body": "It built.",
         "at": "2026-12-02T12:00:00+02:00",
         "updated": "2026-12-02T12:00:00+02:00",
         "read": null,
         "archived_at": null,
         "host": "\(host)",\(extra)
         "from": {
          "app": "Godot",
          "kind": "app"
         },
         "task": null,
         "attachments": \(att.isEmpty ? "[]" : "[\n" + att.joined(separator: ",\n") + "\n ]"),
         "actions": \(actions)
        }

        """
    }

    func put(_ folder: HubFolder, _ id: String = m1, _ text: String? = nil, files: [String: String] = [:]) throws {
        try folder.put("\(id)/message.json", text ?? Self.message(id, files: files.keys.sorted()), "inbox")
        for (name, body) in files { try folder.put("\(id)/\(name)", body, "inbox") }
    }

    func msg(_ folder: HubFolder, _ id: String = m1) -> [String: Any]? {
        HubFolder.read(folder.file("inbox", "\(id)/message.json"))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    // MARK: The merge

    func testMergeCases() throws {
        let doc = try JSONSerialization.jsonObject(with: TestHub.cases("inbox_merge.json")) as! [String: Any]
        let cases = doc["cases"] as! [[String: Any]]
        XCTAssertGreaterThan(cases.count, 10)
        for c in cases {
            let name = c["name"] as! String
            let data = { (k: String) in Data((c[k] as! String).utf8) }
            let got = InboxMerge.merge(base: data("base"), mine: data("mine"), theirs: data("theirs"))
            guard let want = c["expect"] as? [String: Any] else {
                XCTAssertNil(got, "\(name): merged, but the case says it can't be")
                continue
            }
            guard let got, let obj = try? JSONSerialization.jsonObject(with: got) as? [String: Any] else {
                XCTFail("\(name): couldn't merge")
                continue
            }
            XCTAssertEqual(obj as NSDictionary, want as NSDictionary, name)
        }
    }

    func testTheFilesOrderAndFormStay() throws {
        let text = Self.message()
        XCTAssertEqual(String(decoding: InboxJSON(Data(text.utf8))!.data, as: UTF8.self), text)
        XCTAssertEqual(InboxJSON.topKeys(Data(text.utf8)).prefix(4), ["v", "id", "title", "body"])
    }

    // MARK: The page's JSON

    func testTheListAndAMessage() throws {
        let folder = tempFolder("iPhone")
        try put(folder, Self.m1, Self.message(files: ["shot 1.png"], actions: """
        [
          {"kind": "run", "label": "Run", "argv": ["python3", "-m", "unittest", "it's here"], "dir": "/tmp"},
          {"kind": "url", "label": "Docs", "url": "https://nightdrive.sh"}
         ]
        """), files: ["shot 1.png": "PNG!"])
        let old = "20261201-090000-bbbb"
        try put(folder, old, Self.message(old, title: "Old", extra: "\n \"made\": 4100,").replacingOccurrences(
            of: "\"archived_at\": null", with: "\"archived_at\": \"2026-12-01T10:00:00+02:00\""))
        try put(folder, "20261202-110000-cccc", Self.message("20261202-110000-cccc", title: "Read").replacingOccurrences(
            of: "\"read\": null", with: "\"read\": \"\(Self.read)\""))
        try folder.put("not-a-message/message.json", "{}", "inbox")
        let copy = InboxCopy(root: folder.files("inbox"))

        let list = copy.list(InboxCopy.Listing { _ in nil })
        let rows = list["messages"] as! [[String: Any]]
        XCTAssertEqual(rows.map { $0["id"] as! String }, [Self.m1, "20261202-110000-cccc"])
        XCTAssertEqual(list["total"] as? Int, 2)
        XCTAssertEqual(list["unread"] as? Int, 1)
        XCTAssertEqual(list["source"] as? String, "app")
        XCTAssertEqual(list["archived"] as? Bool, false)    // the page knows from these the app has the archive
        XCTAssertEqual(list["query"] as? String, "")
        XCTAssertNil(rows[0]["body"])
        XCTAssertEqual(rows[0]["attachments"] as? Int, 1)
        XCTAssertEqual(rows[0]["actions"] as? Int, 2)
        XCTAssertEqual((rows[0]["from"] as? [String: Any])?["app"] as? String, "Godot")
        let version = list["version"] as! String
        XCTAssertEqual(copy.list(InboxCopy.Listing { $0 == "since" ? version : nil })["same"] as? Bool, true)

        let m = try copy.show(Self.m1)
        XCTAssertEqual(m["body"] as? String, "It built.")
        let files = m["attachments"] as! [[String: Any]]
        XCTAssertEqual(files.first?["url"] as? String, "/api/inbox/\(Self.m1)/files/shot%201.png")
        let actions = m["actions"] as! [[String: Any]]
        XCTAssertEqual(actions[0]["line"] as? String, "python3 -m unittest 'it'\"'\"'s here'")
        XCTAssertNil(actions[1]["line"])

        let (url, type) = try copy.file(Self.m1, "shot 1.png")
        XCTAssertEqual(HubFolder.read(url), Data("PNG!".utf8))
        XCTAssertEqual(type, "image/png")
        for (id, name) in [(Self.m1, "message.json"), (Self.m1, "other.png"), (Self.m1, "../x"), ("nope", "a")] {
            XCTAssertThrowsError(try copy.file(id, name), "\(id)/\(name)")
        }
        XCTAssertThrowsError(try copy.show("20261202-120000-ffff"))
    }

    /// ?archived=1 and ?q= (#4262): the archive's, every word somewhere, unread the inbox's, a version per list
    func testTheArchiveAndTheSearch() throws {
        let folder = tempFolder("iPhone")
        let archived = "\"archived_at\": \"2026-12-01T10:00:00+02:00\""
        try put(folder, Self.m1, Self.message(title: "Build done"))
        let claude = "20261202-110000-cccc"
        try put(folder, claude, Self.message(claude, title: "Review ready").replacingOccurrences(
            of: "\"task\": null", with: "\"task\": 4262").replacingOccurrences(
            of: "\"app\": \"Godot\",\n  \"kind\": \"app\"", with: "\"kind\": \"claude\",\n  \"name\": \"#4262 Inbox "
                + "search\",\n  \"project\": \"nightdrive-companion\",\n  \"session\": \"abcdef0123456789\""))
        let old = "20261201-090000-bbbb"
        try put(folder, old, Self.message(old, title: "Old build").replacingOccurrences(
            of: "\"archived_at\": null", with: archived))
        let cmd = "20261130-090000-dddd"
        try put(folder, cmd, Self.message(cmd, title: "Backup").replacingOccurrences(of: "\"archived_at\": null",
            with: archived).replacingOccurrences(of: "\"app\": \"Godot\",\n  \"kind\": \"app\"",
            with: "\"dir\": \"/home/someone/bin\",\n  \"kind\": \"other\""))
        let copy = InboxCopy(root: folder.files("inbox"))
        let ids = { (q: [String: String]) -> [String] in
            (copy.list(InboxCopy.Listing { q[$0] })["messages"] as! [[String: Any]]).map { $0["id"] as! String }
        }

        let archive = copy.list(InboxCopy.Listing { $0 == "archived" ? "1" : nil })
        XCTAssertEqual((archive["messages"] as! [[String: Any]]).map { $0["id"] as! String }, [old, cmd])
        XCTAssertEqual(archive["archived"] as? Bool, true)
        XCTAssertEqual(archive["total"] as? Int, 2)             // what the list shows
        XCTAssertEqual(archive["unread"] as? Int, 2)            // the inbox's
        XCTAssertEqual(ids(["archived": "0"]), [Self.m1, claude])

        XCTAssertEqual(ids(["q": "BUILD"]), [Self.m1])          // case aside, the inbox's only
        XCTAssertEqual(ids(["q": "build", "archived": "1"]), [old])
        XCTAssertEqual(ids(["q": "built godot"]), [Self.m1])    // every word: the text and the sender
        XCTAssertEqual(ids(["q": "built nope"]), [])
        XCTAssertEqual(ids(["q": "#4262"]), [claude])           // the task number
        XCTAssertEqual(ids(["q": "inbox search · nightdrive-companion"]), [claude])  // a session's name and project
        XCTAssertEqual(ids(["q": "~/bin", "archived": "1"]), [cmd])  // a command's folder as the computer's ~
        let found = copy.list(InboxCopy.Listing { $0 == "q" ? "  godot \t built " : nil })
        XCTAssertEqual(found["query"] as? String, "godot built")    // spaces folded
        XCTAssertEqual(found["total"] as? Int, 1)
        XCTAssertEqual(found["unread"] as? Int, 2)

        // A version per list: the inbox's is the stamp, another's never answers same to it
        let inbox = copy.list(InboxCopy.Listing { _ in nil })["version"] as! String
        let av = archive["version"] as! String
        XCTAssertTrue(av.hasPrefix(inbox + "-"))
        XCTAssertNotEqual(av, found["version"] as? String)
        XCTAssertEqual(copy.list(InboxCopy.Listing { ["archived": "1", "since": av][$0] })["same"] as? Bool, true)
        XCTAssertNil(copy.list(InboxCopy.Listing { $0 == "since" ? av : nil })["same"])
        // As the computer's lib/inbox.py scoped: zlib.crc32(b"1|") is 0xde37285a
        XCTAssertEqual(InboxCopy.Listing.crc32(Data("1|".utf8)), 0xde37285a)
        XCTAssertEqual(InboxCopy.Listing.label(["kind": "claude", "session": "0123456789ab", "account": "work"]),
                       "Claude 01234567 · work")
    }

    func testMarksKeepTheFirstTimeAndNeverUpdated() async throws {
        let folder = tempFolder("iPhone")
        try put(folder)
        let copy = InboxCopy(root: folder.files("inbox"))
        let writes = Writes()
        let write: InboxCopy.Write = { p, d in
            await writes.add(p)
            try HubFolder.write(folder.file("inbox", p), d)
        }
        _ = try await copy.mark(Self.m1, .read, write: write)
        let first = msg(folder)?["read"] as? String
        XCTAssertNotNil(first)
        _ = try await copy.mark(Self.m1, .read, write: write)     // read again: its time kept, nothing written
        XCTAssertEqual(msg(folder)?["read"] as? String, first)
        _ = try await copy.mark(Self.m1, .archive, write: write)
        _ = try await copy.mark(Self.m1, .unread, write: write)
        let m = msg(folder)!
        XCTAssertTrue(m["read"] is NSNull)
        XCTAssertNotNil(m["archived_at"] as? String)
        XCTAssertEqual(m["updated"] as? String, "2026-12-02T12:00:00+02:00")
        let count = await writes.paths.count
        XCTAssertEqual(count, 3)
        // Only the marked lines changed: the rest of the file as the computer wrote it
        let text = folder.text("\(Self.m1)/message.json", "inbox")!
        XCTAssertTrue(text.hasPrefix("{\n \"v\": 1,\n \"id\": \"\(Self.m1)\",\n \"title\": \"Build done\""), text)
        _ = try await copy.mark(Self.m1, .unarchive, write: write)
        XCTAssertTrue(msg(folder)!["archived_at"] is NSNull)
        let list = copy.list(InboxCopy.Listing { _ in nil })
        XCTAssertEqual(list["unread"] as? Int, 1)
    }

    func testRanges() throws {
        let r = { (h: String?) in try InboxCopy.byteRange(h, size: 100) }
        XCTAssertNil(try r(nil))
        XCTAssertEqual(try r("bytes=0-1").map { [$0.0, $0.1] }, [0, 1])
        XCTAssertEqual(try r("bytes=10-").map { [$0.0, $0.1] }, [10, 99])
        XCTAssertEqual(try r("bytes=90-500").map { [$0.0, $0.1] }, [90, 99])
        XCTAssertEqual(try r("bytes=-30").map { [$0.0, $0.1] }, [70, 99])
        XCTAssertEqual(try r("bytes=-500").map { [$0.0, $0.1] }, [0, 99])
        XCTAssertNil(try r("bytes=0-1,5-9"))
        XCTAssertNil(try r("items=0-1"))
        for bad in ["bytes=100-", "bytes=5-2", "bytes=-0"] { XCTAssertThrowsError(try r(bad), bad) }
    }

    func testWhatTheRuleTakes() {
        let rule = InboxRule()
        XCTAssertTrue(rule.accept("\(Self.m1)/message.json"))
        XCTAssertTrue(rule.accept("\(Self.m1)/shot.png"))
        XCTAssertFalse(rule.accept("\(Self.m1)/history/1.json"))
        XCTAssertFalse(rule.accept("\(Self.m1)/.tmp"))
        XCTAssertFalse(rule.accept("archive/\(Self.m1)/message.json"))
        XCTAssertFalse(rule.accept("20261202-120000-AAAA/message.json"))
        XCTAssertTrue(rule.keepsBase("\(Self.m1)/message.json"))
        XCTAssertFalse(rule.keepsBase("\(Self.m1)/shot.png"))
    }

    // MARK: Through the Hub

    func sync(_ folder: HubFolder, _ hub: TestHub) async throws -> HubReport {
        var client = hub.client
        let info = try await client.info()
        client.server = info.server
        let newest = try await client.collections()
        return try await HubSync(hub: client, rule: InboxRule(), folder: folder)
            .run(server: info.server!, newest: newest["inbox"])
    }

    func names(_ folder: HubFolder, _ id: String = m1) -> [String]? {
        try? FileManager.default.contentsOfDirectory(atPath: folder.files("inbox").appendingPathComponent(id).path).sorted()
    }

    func two() async throws -> (HubFolder, HubFolder, TestHub) {
        let hub = try TestHub()
        let a = tempFolder("laptop"), b = tempFolder("iPhone")
        try put(a, files: ["shot.png": "PNG"])
        _ = try await sync(a, hub)
        _ = try await sync(b, hub)
        return (a, b, hub)
    }

    func testAMessageAndItsFilesTravelButNotItsHistory() async throws {
        let hub = try TestHub()
        let a = tempFolder("laptop"), b = tempFolder("iPhone")
        try put(a, files: ["shot.png": "PNG"])
        try a.put("\(Self.m1)/history/1.json", "{}", "inbox")
        _ = try await sync(a, hub)
        _ = try await sync(b, hub)
        XCTAssertEqual(names(b), ["message.json", "shot.png"])
        XCTAssertEqual(msg(b)?["host"] as? String, "laptop")
    }

    func testReadHereArchivedThereMeet() async throws {
        let (a, b, hub) = try await two()
        let write = { (f: HubFolder) -> InboxCopy.Write in { p, d in try HubFolder.write(f.file("inbox", p), d) } }
        _ = try await InboxCopy(root: a.files("inbox")).mark(Self.m1, .archive, write: write(a))
        _ = try await InboxCopy(root: b.files("inbox")).mark(Self.m1, .read, write: write(b))
        _ = try await sync(a, hub)
        let rep = try await sync(b, hub)
        XCTAssertEqual(rep.merged, ["\(Self.m1)/message.json"])
        _ = try await sync(a, hub)
        for f in [a, b] {
            XCTAssertNotNil(msg(f)?["read"] as? String)
            XCTAssertNotNil(msg(f)?["archived_at"] as? String)
        }
        XCTAssertEqual(a.text("\(Self.m1)/message.json", "inbox"), b.text("\(Self.m1)/message.json", "inbox"))
    }

    func testAnUpdateIsNewsAgainOnBoth() async throws {
        let (a, b, hub) = try await two()
        _ = try await InboxCopy(root: b.files("inbox")).mark(Self.m1, .read) { p, d in
            try HubFolder.write(b.file("inbox", p), d)
        }
        _ = try await sync(b, hub)
        try put(a, Self.m1, Self.message().replacingOccurrences(of: "It built.", with: "Failed after all")
            .replacingOccurrences(of: "\"updated\": \"2026-12-02T12:00:00+02:00\"",
                                  with: "\"updated\": \"2026-12-02T14:00:00+02:00\""))
        _ = try await sync(a, hub)
        _ = try await sync(b, hub)
        _ = try await sync(a, hub)
        for f in [a, b] {
            XCTAssertEqual(msg(f)?["body"] as? String, "Failed after all")
            XCTAssertTrue(msg(f)?["read"] is NSNull)
        }
    }

    func testAMessageDeletedElsewhereGoesWithItsFolder() async throws {
        let (a, b, hub) = try await two()
        try FileManager.default.removeItem(at: a.files("inbox").appendingPathComponent(Self.m1))
        _ = try await sync(a, hub)
        let rep = try await sync(b, hub)
        XCTAssertGreaterThanOrEqual(rep.deletedHere, 1)
        XCTAssertNil(names(b))
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.kept("trash", "inbox").path))
    }

    // MARK: Taken back by its sender on the laptop while the phone marked it (#4914, Nightdrive #4680)

    // Gone with its folder from both and the Hub, in any order: before, the mark brought message.json back alone, a
    // message without its pictures on every computer

    func mark(_ f: HubFolder, _ how: InboxCopy.Mark = .read) async throws {
        _ = try await InboxCopy(root: f.files("inbox")).mark(Self.m1, how) { p, d in
            try HubFolder.write(f.file("inbox", p), d)
        }
    }

    func takeBack(_ a: HubFolder) throws {
        try FileManager.default.removeItem(at: a.files("inbox").appendingPathComponent(Self.m1))
    }

    /// The paths live on the Hub
    func onHub(_ hub: TestHub) async throws -> [String] {
        var live: [String: Bool] = [:], since = 0
        while true {
            let page = try await hub.client.changes("inbox", since: since)
            for c in page.changes { live[c.path] = !c.deleted }
            since = page.cursor
            if page.more != true { break }
        }
        return live.filter(\.value).keys.sorted()
    }

    func goneEverywhere(_ a: HubFolder, _ b: HubFolder, _ hub: TestHub) async throws {
        for _ in 0..<2 {
            _ = try await sync(a, hub)
            _ = try await sync(b, hub)
        }
        XCTAssertNil(names(a))
        XCTAssertNil(names(b))
        let left = try await onHub(hub)
        XCTAssertEqual(left, [])
    }

    /// A sync whose pull misses what the other device did just before it, as when that came between this sync's fetch
    /// and its send: its cursor moved past the Hub's newest first
    func syncPastTheNews(_ f: HubFolder, _ hub: TestHub) async throws -> HubReport {
        var man = HubManifest.load(f, "inbox")
        man.cursor = try await hub.client.collections()["inbox"] ?? man.cursor
        try man.save(f, "inbox")
        return try await sync(f, hub)
    }

    func testTakenBackAfterTheMarkReachedTheHub() async throws {
        let (a, b, hub) = try await two()
        try await mark(b)
        _ = try await sync(b, hub)
        try takeBack(a)
        let rep = try await sync(a, hub)
        XCTAssertEqual(rep.revived, [])
        XCTAssertNil(names(a))
        try await goneEverywhere(a, b, hub)
    }

    func testMarkedBeforeTheDeletionReachedIt() async throws {
        let (a, b, hub) = try await two()
        try await mark(b)
        try await mark(b, .archive)
        try takeBack(a)
        _ = try await sync(a, hub)
        let rep = try await sync(b, hub)
        XCTAssertEqual(rep.revived, [])
        XCTAssertNil(names(b))
        try await goneEverywhere(a, b, hub)
    }

    func testTakenBackWhileUpdatedElsewhere() async throws {
        let (a, b, hub) = try await two()
        try put(b, Self.m1, Self.message(files: ["shot.png"]).replacingOccurrences(of: "It built.", with: "Still running")
            .replacingOccurrences(of: "\"updated\": \"2026-12-02T12:00:00+02:00\"",
                                  with: "\"updated\": \"2026-12-02T14:00:00+02:00\""))
        _ = try await sync(b, hub)
        try takeBack(a)
        try await goneEverywhere(a, b, hub)
    }

    func testTakenBackWhileAnUpdateAddedAFile() async throws {
        // The file the update added isn't fetched into the folder taken back, and goes from the Hub with the rest
        let (a, b, hub) = try await two()
        try put(b, Self.m1, Self.message(files: ["q.png", "shot.png"]).replacingOccurrences(
            of: "\"updated\": \"2026-12-02T12:00:00+02:00\"", with: "\"updated\": \"2026-12-02T14:00:00+02:00\""),
            files: ["q.png": "PNG2"])
        _ = try await sync(b, hub)
        try takeBack(a)
        _ = try await sync(a, hub)
        XCTAssertNil(names(a))
        let left = try await onHub(hub)
        XCTAssertEqual(left, [])
        try await goneEverywhere(a, b, hub)
    }

    func testTakenBackBetweenTheMarksFetchAndSend() async throws {
        // The phone's send of its mark finds the message deleted on the Hub: put away, not sent back
        let (a, b, hub) = try await two()
        try await mark(b)
        try takeBack(a)
        _ = try await sync(a, hub)
        let rep = try await syncPastTheNews(b, hub)
        XCTAssertEqual(rep.revived, [])
        XCTAssertNil(names(b))
        try await goneEverywhere(a, b, hub)
    }

    func testMarkedBetweenTheDeletionsFetchAndSend() async throws {
        // The laptop's deletion finds the mark on the Hub: made again on the mark's version, nothing comes back
        let (a, b, hub) = try await two()
        try await mark(b)
        try takeBack(a)
        _ = try await sync(b, hub)
        let rep = try await syncPastTheNews(a, hub)
        XCTAssertEqual(rep.revived, [])
        XCTAssertNil(names(a))
        try await goneEverywhere(a, b, hub)
    }
}

private actor Writes {
    var paths: [String] = []
    func add(_ p: String) { paths.append(p) }
}
