import Foundation
import XCTest

@testable import HubSync

/// Podcasts in the app (Nightdrive #5741): the Hub's shared cases of its ids and merges, a feed read here, the changes a
/// person makes (as plugins/podcasts/lib/changes.py makes them), and two devices through a real Hub.
final class PodcastsTests: XCTestCase {
    typealias JSON = [String: Any]

    // MARK: The shared cases

    func testCases() throws {
        let doc = try JSONSerialization.jsonObject(with: TestHub.cases("podcasts_merge.json")) as! JSON
        for c in doc["ids"] as! [JSON] {
            let given = c["given"] as! String
            XCTAssertEqual(PodcastAddress.feed(given), c["address"] as! String, given)
            if c["id"] as! String != "" { XCTAssertEqual(PodcastAddress.id(given), c["id"] as! String, given) }
        }
        let cases = doc["cases"] as! [JSON]
        XCTAssertGreaterThan(cases.count, 5)
        for c in cases {
            let name = c["name"] as! String, path = c["path"] as! String
            let data = { (key: String) in (c[key] as? String).map { Data($0.utf8) } }
            let got = PodcastsMerge.merge(path, base: data("base"), mine: data("mine")!, theirs: data("theirs")!)
            guard let want = c["expect"] as? JSON else {
                XCTAssertNil(got.flatMap { PodcastsMerge.parse(path, $0) }, name)
                continue
            }
            let doc = try got.map { try JSONSerialization.jsonObject(with: $0) as! JSON }
            XCTAssertTrue(doc.map { PodcastsMerge.same($0, want) } ?? false, "\(name): \(String(describing: doc))")
        }
    }

    func testNames() {
        XCTAssertNotNil(PodcastsMerge.kind("places/aaaaaaaaaaaaaaaa/1111111111111111.json"))
        for bad in ["places/aaaaaaaaaaaaaaaa/../1111111111111111.json", "subs/AAAAAAAAAAAAAAAA.json", "subs/a.json", "other.json",
                    "places/aaaaaaaaaaaaaaaa.json", "queue.json/aaaaaaaaaaaaaaaa.json"] {
            XCTAssertNil(PodcastsMerge.kind(bad), bad)
        }
    }

    func testLocalAddresses() {
        for host in ["127.0.0.1", "10.1.2.3", "192.168.1.1", "172.20.0.1", "100.100.1.1", "169.254.169.254", "0x7f000001", "2130706433",
                     "localhost", "nas", "nas.local", "laptop.tailnet.ts.net", "::1", "[fd7a::1]", "fe80::1", "::ffff:10.0.0.1"] {
            XCTAssertTrue(PodcastAddress.isLocal(host: host), host)
        }
        for host in ["example.com", "1.1.1.1", "172.32.0.1", "100.128.0.1", "2606:4700::1111"] {
            XCTAssertFalse(PodcastAddress.isLocal(host: host), host)
        }
        XCTAssertEqual(PodcastAddress.ask("http://example.com/a.mp3?x=1", local: false)?.absoluteString, "https://example.com/a.mp3?x=1")
        XCTAssertNil(PodcastAddress.ask("http://192.168.1.1/admin", local: false))
        XCTAssertEqual(PodcastAddress.ask("http://192.168.1.5:80/a.mp3", local: true)?.absoluteString, "http://192.168.1.5/a.mp3")
        XCTAssertNil(PodcastAddress.ask("file:///etc/passwd", local: true))
    }

    // MARK: A feed

    static func feedXML(_ items: String) -> Data {
        Data("""
        <?xml version="1.0"?><rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel>
        <title>Harbour &amp; Fog</title><itunes:author>Mill Lane</itunes:author><description><![CDATA[<p>Boats.</p><p>And <b>towns</b> &amp; rope.</p>]]></description>
        <itunes:image href="/cover.png"/>\(items)</channel></rss>
        """.utf8)
    }

    static let items = """
    <item><title>Fog</title><guid>fog-1</guid><pubDate>Tue, 22 Dec 2026 06:00:00 +0200</pubDate><itunes:duration>38:05</itunes:duration>
    <description>What it sounds like.</description><enclosure url="fog.mp3" type="audio/mpeg" length="1234"/></item>
    <item><title>Rope</title><pubDate>Mon, 21 Dec 2026 06:00:00 GMT</pubDate><itunes:duration>2460</itunes:duration>
    <enclosure url="https://cdn.example.com/rope.mp3?token=abc" type="audio/mpeg"/></item>
    <item><title>A text post</title><guid>text</guid></item>
    """

    func testFeed() throws {
        let doc = try PodcastFeed.parse(Self.feedXML(Self.items), address: "https://feeds.example.com/harbour.xml")
        XCTAssertEqual(doc["title"] as? String, "Harbour & Fog")
        XCTAssertEqual(doc["author"] as? String, "Mill Lane")
        XCTAssertEqual(doc["about"] as? String, "Boats.\nAnd towns & rope.")
        XCTAssertEqual(doc["image"] as? String, "https://feeds.example.com/cover.png")
        let eps = doc["episodes"] as! [JSON]
        XCTAssertEqual(eps.map { $0["title"] as! String }, ["Fog", "Rope"])
        XCTAssertEqual(eps[0]["id"] as? String, PodcastAddress.hash("fog-1"))
        XCTAssertEqual(eps[0]["url"] as? String, "https://feeds.example.com/fog.mp3")
        XCTAssertEqual(eps[0]["secs"] as? Int, 2285)
        XCTAssertEqual(eps[0]["published"] as? Int, 1_797_912_000)
        XCTAssertEqual(eps[1]["id"] as? String, PodcastAddress.hash("https://cdn.example.com/rope.mp3"), "without its token")
        XCTAssertNotNil(PodcastsMerge.parse("feeds/\(doc["id"]!).json", PodcastsMerge.dump(doc)))
    }

    func testFeedsThatArent() {
        XCTAssertThrowsError(try PodcastFeed.parse(Data("<html><body>hi</body></html>".utf8), address: "https://example.com/"))
        XCTAssertThrowsError(try PodcastFeed.parse(Data("no".utf8), address: "https://example.com/"))
        let bomb = "<?xml version=\"1.0\"?><!DOCTYPE rss [<!ENTITY a \"aaaa\"><!ENTITY b \"&a;&a;\">]><rss><channel><title>&b;</title></channel></rss>"
        XCTAssertThrowsError(try PodcastFeed.parse(Data(bomb.utf8), address: "https://example.com/"))
        let loose = Self.feedXML(Self.items.replacingOccurrences(of: "What it sounds like.", with: "AT&T &nbsp;ä"))
        XCTAssertNoThrow(try PodcastFeed.parse(loose, address: "https://example.com/f"), "an & that isn't XML's is mended")
    }

    // MARK: A device

    final class Device: @unchecked Sendable {
        let folder: HubFolder
        let copy: PodcastsCopy
        init(_ name: String) {
            folder = tempFolder(name)
            copy = PodcastsCopy(root: folder.files("podcasts"), looks: folder.root.appendingPathComponent("looks"), device: name)
        }
        var change: PodcastsCopy.Change {
            let folder = folder
            return .init(write: { p, d, _ in try HubFolder.write(folder.file("podcasts", p), d) },
                         remove: { p in HubFolder.remove(folder.file("podcasts", p)) })
        }
        func sync(_ hub: TestHub) async throws -> HubReport {
            var client = hub.client
            let info = try await client.info()
            client.server = info.server
            let newest = try await client.collections()
            return try await HubSync(hub: client, rule: PodcastsRule(), folder: folder).run(server: info.server!, newest: newest["podcasts"])
        }
        func place(_ ep: String) -> Double { PodcastsMerge.number(copy.place(ep)["place"]) ?? -1 }
        var titles: [String] { copy.queue.map { $0["title"] as! String } }
    }

    static let address = "https://feeds.example.com/harbour.xml"
    func doc(_ n: Int = 4) throws -> JSON {
        let now = Date().timeIntervalSince1970, f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
        let items = (1...n).map { i in
            "<item><title>E\(i)</title><guid>g\(i)</guid><pubDate>\(f.string(from: Date(timeIntervalSince1970: now - Double(i) * 86400)))</pubDate>"
                + "<enclosure url=\"e\(i).mp3\" type=\"audio/mpeg\"/></item>"
        }.joined()
        return try PodcastFeed.parse(Self.feedXML(items), address: Self.address)
    }
    let pid = PodcastAddress.id(PodcastsTests.address)
    func ep(_ i: Int) -> String { "\(pid)/\(PodcastAddress.hash("g\(i)"))" }

    func testChanges() async throws {
        let d = Device("iPhone"), c = d.copy, change = d.change
        try c.keepLook(try doc())
        XCTAssertEqual((c.view(page: pid)["page"] as? JSON)?["subscribed"] as? Bool, false, "looked at before subscribing")
        XCTAssertTrue((c.view()["new"] as! [JSON]).isEmpty)
        try await c.subscribe(try doc(), change)
        XCTAssertEqual((c.view()["new"] as! [JSON]).map { $0["title"] as! String }, ["E1", "E2", "E3", "E4"])

        try await c.queueAdd(ep(1), change)
        try await c.queueAdd(ep(2), change)
        try await c.queueAdd(ep(3), at: 1, change)
        XCTAssertEqual(d.titles, ["E3", "E1", "E2"])
        try await c.queueMove(ep(2), to: 1, change)
        XCTAssertEqual(d.titles, ["E2", "E3", "E1"])

        // One started leaves Up Next; the half-heard one before it goes first there
        try await c.start(ep(2), change)
        try await c.setPlace(ep(2), 61.25, secs: 300.4, change)
        XCTAssertEqual(d.folder.text("places/\(ep(2)).json", "podcasts")?.contains("\"place\":61.3") ?? false
                       || d.folder.text("places/\(ep(2)).json", "podcasts")?.contains("\"place\":61.2") ?? false, true)
        try await c.start(ep(4), change)
        XCTAssertEqual(d.titles, ["E2", "E3", "E1"])
        XCTAssertEqual(c.now?["title"] as? String, "E4")
        // Heard: nothing plays, and it is new no more
        try await c.setPlayed(ep(4), true, change)
        XCTAssertNil(c.now)
        XCTAssertFalse((c.view()["new"] as! [JSON]).contains { $0["title"] as! String == "E4" })
        // Unsubscribed: its page and Up Next go on
        try await c.unsubscribe(pid, change)
        XCTAssertTrue((c.view()["podcasts"] as! [JSON]).isEmpty)
        XCTAssertEqual(((c.view(page: pid)["page"] as? JSON)?["items"] as? [JSON])?.count, 4)
        XCTAssertEqual((c.view()["queue"] as! [JSON]).first?["feed"] as? String, Self.address)
        do { try await c.queueAdd("../../x", change); XCTFail("not an episode") } catch {}
    }

    /// `at` is later than what was seen, though this device's clock is behind
    func testStamp() async throws {
        let d = Device("iPhone")
        let ahead = Int(Date().timeIntervalSince1970 * 1000) + 3_600_000
        try d.folder.put("places/\(ep(1)).json", "{\"v\":1,\"id\":\"\(ep(1))\",\"at\":\(ahead),\"place\":5,\"played\":false,\"by\":\"laptop\"}", "podcasts")
        let at = try await d.copy.setPlace(ep(1), 9, d.change)
        XCTAssertEqual(at, ahead + 1)
    }

    /// What plays is written at each start, also the same again: another device's start may be on its way here
    func testStartSaysSoAgain() async throws {
        let d = Device("iPhone"), at = { PodcastsMerge.number(d.copy.read(PodcastsMerge.now)?["at"]) ?? 0 }
        try d.copy.keepLook(try doc())
        try await d.copy.start(ep(1), d.change)
        let first = at()
        try await d.copy.start(ep(1), d.change)
        XCTAssertGreaterThan(at(), first)
    }

    /// Up Next made here in the moment a first sync brought the Hub's: neither is lost
    func testNewFileMeetsTheSyncs() async throws {
        let mine = Device("iPhone"), theirs = Device("laptop")
        for d in [mine, theirs] { try d.copy.keepLook(try doc()) }
        try await mine.copy.queueAdd(ep(1), mine.change)
        try await theirs.copy.queueAdd(ep(2), theirs.change)
        let folder = tempFolder("both"), engine = HubEngine(folder: folder, rules: [PodcastsRule()], url: nil) { _ in }
        let read = { (d: Device) in try Data(contentsOf: d.folder.file("podcasts", PodcastsMerge.queue)) }
        try HubFolder.write(folder.file("podcasts", PodcastsMerge.queue), try read(theirs))
        try await engine.write("podcasts", PodcastsMerge.queue, try read(mine), base: nil, new: true)
        let doc = PodcastsMerge.parse(PodcastsMerge.queue, try Data(contentsOf: folder.file("podcasts", PodcastsMerge.queue)))
        XCTAssertEqual(Set((doc?["items"] as? [JSON] ?? []).map(PodcastsMerge.id)), [ep(1), ep(2)])
    }

    // MARK: Through a Hub

    func testTwoDevices() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        let phone = Device("iPhone"), laptop = Device("laptop")
        // Both had something before the Hub: nothing is lost
        for d in [phone, laptop] {
            try d.copy.keepLook(try doc())
            try await d.copy.subscribe(try doc(), d.change)
        }
        try await phone.copy.queueAdd(ep(1), phone.change)
        try await laptop.copy.queueAdd(ep(2), laptop.change)
        for d in [phone, laptop, phone, laptop] { _ = try await d.sync(hub) }
        XCTAssertEqual(Set(phone.titles), ["E1", "E2"])
        XCTAssertEqual(phone.titles, laptop.titles)

        // Played on the phone with the Hub out of reach, then on the computer from the same place
        try await phone.copy.start(ep(1), phone.change)
        try await phone.copy.setPlace(ep(1), 754, secs: 1800, phone.change)
        let sent = try await phone.sync(hub)
        XCTAssertGreaterThan(sent.sent, 0)
        _ = try await laptop.sync(hub)
        XCTAssertEqual(laptop.place(ep(1)), 754)
        XCTAssertEqual(laptop.copy.now?["title"] as? String, "E1")
        XCTAssertEqual(laptop.titles, ["E2"])

        // Both went on: the later one's place, whichever syncs first, and no copy kept
        try await phone.copy.setPlace(ep(1), 800, phone.change)
        try await Task.sleep(nanoseconds: 5_000_000)
        try await laptop.copy.setPlace(ep(1), 790, laptop.change)
        _ = try await laptop.sync(hub)
        let r = try await phone.sync(hub)
        XCTAssertEqual(phone.place(ep(1)), 790)
        XCTAssertTrue(r.keptBoth.isEmpty)

        // Unsubscribed on one, gone from both, and nothing in the kept trash
        try await laptop.copy.unsubscribe(pid, laptop.change)
        _ = try await laptop.sync(hub)
        _ = try await phone.sync(hub)
        XCTAssertFalse(phone.copy.subscribed(pid))
        XCTAssertFalse(FileManager.default.fileExists(atPath: phone.folder.kept("trash", "podcasts").path))
    }

    /// A file that isn't Podcasts' is neither taken nor sent
    func testRefuses() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        let d = Device("iPhone")
        _ = try await hub.put("queue.json", "not json", base: 0, collection: "podcasts")
        try d.folder.put("now.json", "{}", "podcasts")
        let r = try await d.sync(hub)
        XCTAssertNil(d.folder.text("queue.json", "podcasts"))
        XCTAssertEqual(Set(r.skipped.keys), ["queue.json", "now.json"])
        let onHub = try await hub.get("now.json", collection: "podcasts")
        XCTAssertEqual(onHub.version, 0)
    }

    /// The feeds are the Hub's while its service says it fetches, else this device's own look
    func testWhoseFeed() throws {
        let d = Device("iPhone")
        try d.copy.keepLook(try doc(2))
        try d.folder.put("feeds/\(pid).json", String(decoding: PodcastsMerge.dump(try doc(4)), as: UTF8.self), "podcasts")
        XCTAssertEqual(d.copy.episodes(pid).count, 2)
        let now = Int(Date().timeIntervalSince1970)
        try d.folder.put("fetcher.json", "{\"v\":1,\"by\":\"hub\",\"at\":\(now),\"errors\":{}}", "podcasts")
        XCTAssertEqual(d.copy.episodes(pid).count, 4)
        try d.folder.put("fetcher.json", "{\"v\":1,\"by\":\"hub\",\"at\":\(now - 4 * 86400),\"errors\":{}}", "podcasts")
        XCTAssertFalse(d.copy.hubFetches())
    }
}
