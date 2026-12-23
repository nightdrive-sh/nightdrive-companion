import Foundation

/// Podcasts on this device (Nightdrive #5741): the app's copy of the Hub's `podcasts` read as the page's Podcasts view
/// shows it, and changed as Nightdrive's plugins/podcasts/lib/changes.py does (PodcastsCopy+Changes). Without a Hub the
/// copy is this device's own library: nothing else reads it.
///
/// `looks` is this device's own, never synced: the feeds it fetched itself, one looked at before subscribing to it, and
/// the subscriptions' while no Hub's service fetches them (hubFetches). The Hub's file of a feed goes over them, as the
/// app never writes feeds/: two readers of one feed that differ in a comma would write over one another every hour.
final class PodcastsCopy: @unchecked Sendable {
    typealias JSON = [String: Any]
    /// Writes a file of the copy: its path, its content, and what it was as the change was made (HubEngine.write)
    typealias Write = @Sendable (String, Data, Data?) async throws -> Void
    typealias Remove = @Sendable (String) async -> Void

    struct Change {
        let write: Write
        let remove: Remove
    }

    struct Problem: LocalizedError {
        let status: Int
        let message: String
        var errorDescription: String? { message }
    }

    static let newDays = 14                             // New episodes goes this far back, as the window's
    static let hubLate: TimeInterval = 3 * 24 * 3600    // a Hub that hasn't said it fetches for so long doesn't
    static let lookKept: TimeInterval = 60 * 24 * 3600  // a look nothing needs goes after this

    let root: URL
    let looks: URL
    /// This device's name in what it changes (`by`): "iPhone", which the others show as where it plays
    let device: String

    init(root: URL, looks: URL, device: String) {
        self.root = root
        self.looks = looks
        self.device = device
    }

    // MARK: Files

    /// The feeds parsed, by their file's time and size: the page asks for the view often, and a feed is some 200 kB
    private var parsed: [URL: (stamp: String, doc: JSON)] = [:]
    private let lock = NSLock()

    private func load(_ url: URL, as path: String) -> JSON? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let stamp = "\((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) \(a[.size] ?? 0)"
        lock.lock()
        defer { lock.unlock() }
        if let kept = parsed[url], kept.stamp == stamp { return kept.doc }
        guard let data = HubFolder.read(url), let doc = PodcastsMerge.parse(path, data) else {
            parsed[url] = nil
            return nil
        }
        // Small files changed twice in a moment have the same time and size: only the big ones are kept
        if data.count > 4096 { parsed[url] = (stamp, doc) }
        return doc
    }

    func data(_ path: String) -> Data? { HubFolder.read(HubFolder.join(root, path)) }
    func read(_ path: String) -> JSON? { load(HubFolder.join(root, path), as: path) }

    func ids(_ kind: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(kind).path)) ?? []
        return names.filter { PodcastsMerge.kind("\(kind)/\($0)") != nil }.map { String($0.dropLast(5)) }.sorted()
    }

    func subscribed(_ pid: String) -> Bool { read("subs/\(pid).json") != nil }

    func place(_ ep: String) -> JSON { read("places/\(ep).json") ?? ["place": 0, "played": false, "at": 0] }
    var queue: [JSON] { read(PodcastsMerge.queue)?["items"] as? [JSON] ?? [] }
    var now: JSON? { read(PodcastsMerge.now)?["episode"] as? JSON }

    /// Whether the Hub's service keeps the feeds: it says so in fetcher.json each day
    func hubFetches(_ now: Date = Date()) -> Bool {
        guard let f = read(PodcastsMerge.fetcher), f["by"] as? String == "hub" else { return false }
        return now.timeIntervalSince1970 - (PodcastsMerge.number(f["at"]) ?? 0) < Self.hubLate
    }

    // MARK: Feeds

    private func lookFile(_ pid: String) -> URL { looks.appendingPathComponent(pid + ".json") }

    func lookAge(_ pid: String, _ now: Date = Date()) -> TimeInterval? {
        let a = try? FileManager.default.attributesOfItem(atPath: lookFile(pid).path)
        return (a?[.modificationDate] as? Date).map { now.timeIntervalSince($0) }
    }

    func keepLook(_ doc: JSON) throws {
        guard let pid = doc["id"] as? String, PodcastsMerge.isID(pid) else { return }
        try HubFolder.write(lookFile(pid), PodcastsMerge.dump(doc))
        let used = Set((queue + [now].compactMap { $0 }).map { Self.podcast(of: PodcastsMerge.id($0)) } + ids("subs"))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: looks.path)) ?? [] {
            let other = String(name.dropLast(5))
            if !used.contains(other), let age = lookAge(other), age > Self.lookKept { HubFolder.remove(lookFile(other)) }
        }
    }

    func look(_ pid: String) -> JSON? { load(lookFile(pid), as: "feeds/\(pid).json") }

    /// The podcast's feed as this device knows it: the Hub's, else its own look; where no Hub fetches, the look first
    func feed(_ pid: String) -> JSON? {
        guard PodcastsMerge.isID(pid) else { return nil }
        return hubFetches() ? read("feeds/\(pid).json") ?? look(pid) : look(pid) ?? read("feeds/\(pid).json")
    }

    /// The address of a podcast's feed, "" when it isn't known here
    func address(_ pid: String) -> String {
        (read("subs/\(pid).json") ?? feed(pid))?["feed"] as? String ?? ""
    }

    /// Whether the user added the podcast from their local network: only then may its sound and pictures be there
    func isLocal(_ pid: String) -> Bool {
        URL(string: address(pid))?.host.map(PodcastAddress.isLocal) ?? false
    }

    /// Whether the picture is one of a podcast on the local network
    func isLocalPicture(_ url: String) -> Bool {
        ids("subs").filter(isLocal).contains { pid in
            let f = feed(pid)
            return f?["image"] as? String == url || read("subs/\(pid).json")?["image"] as? String == url
                || (f?["episodes"] as? [JSON])?.contains { $0["image"] as? String == url } == true
        }
    }

    // MARK: What the page shows

    static func podcast(of ep: String) -> String { ep.split(separator: "/").first.map(String.init) ?? "" }
    private static func text(_ d: JSON?, _ key: String) -> String { d?[key] as? String ?? "" }
    private static func number(_ d: JSON?, _ key: String) -> Double { PodcastsMerge.number(d?[key]) ?? 0 }

    /// A podcast's row: its subscription's facts, or a feed's that isn't subscribed to
    func podcast(_ pid: String, errors: JSON = [:]) -> JSON {
        let sub = read("subs/\(pid).json"), feed = feed(pid)
        func fact(_ key: String) -> String {
            let f = Self.text(feed, key)
            return f.isEmpty ? Self.text(sub, key) : f
        }
        let list = feed?["episodes"] as? [JSON] ?? []
        return ["id": pid, "title": fact("title"), "author": fact("author"), "about": Self.text(feed, "about"), "image": fact("image"),
                "link": Self.text(feed, "link"), "feed": fact("feed"), "subscribed": sub != nil, "episodes": list.count,
                "latest": list.map { Self.number($0, "published") }.max() ?? 0,
                "error": sub == nil ? "" : Self.text(errors[pid] as? JSON, "why")]
    }

    /// An episode as Up Next and now.json keep it: shown and played without its feed, on any device
    static func snapshot(_ feed: JSON, _ e: JSON) -> JSON {
        let own = text(e, "image")
        return ["id": "\(text(feed, "id"))/\(text(e, "id"))", "podcast": text(feed, "title"), "title": text(e, "title"),
                "url": text(e, "url"), "type": text(e, "type"), "secs": e["secs"] ?? 0, "published": e["published"] ?? 0,
                "image": own.isEmpty ? text(feed, "image") : own]
    }

    private func placed(_ snap: JSON, _ queued: Set<String>, about: String, link: String, feed: String) -> JSON {
        let id = PodcastsMerge.id(snap), p = place(id)
        let secs = Self.number(p, "secs")
        var e = snap
        e["secs"] = secs > 0 ? secs : Self.number(snap, "secs")
        e["about"] = about
        e["link"] = link
        e["place"] = p["place"] ?? 0
        e["played"] = p["played"] ?? false
        e["queued"] = queued.contains(id)
        e["at"] = p["at"] ?? 0
        e["by"] = Self.text(p, "by")
        if !feed.isEmpty { e["feed"] = feed }
        return e
    }

    func episodes(_ pid: String, since: Double = -1) -> [JSON] {
        guard let doc = feed(pid) else { return [] }
        let queued = Set(queue.map(PodcastsMerge.id)), feed = subscribed(pid) ? "" : Self.text(doc, "feed")
        return (doc["episodes"] as? [JSON] ?? []).filter { Self.number($0, "published") > since }.map { e in
            placed(Self.snapshot(doc, e), queued, about: Self.text(e, "about"), link: Self.text(e, "link"), feed: feed)
        }
    }

    /// One of Up Next's or what plays: its snapshot, with its notes when its feed is here
    private func told(_ snap: JSON, _ queued: Set<String>) -> JSON {
        let id = PodcastsMerge.id(snap), pid = Self.podcast(of: id), doc = feed(pid)
        let e = (doc?["episodes"] as? [JSON])?.first { "\(pid)/\(Self.text($0, "id"))" == id }
        return placed(snap, queued, about: Self.text(e, "about"), link: Self.text(e, "link"),
                      feed: subscribed(pid) ? "" : address(pid))
    }

    /// The subscriptions, New episodes, Up Next and what plays, as Nightdrive's window.py view; `page`: the podcast whose
    /// page is open, which comes along
    func view(page: String = "", now date: Date = Date()) -> JSON {
        let errors = read(PodcastsMerge.fetcher)?["errors"] as? JSON ?? [:]
        let subs = ids("subs"), items = queue, queued = Set(items.map(PodcastsMerge.id))
        let since = date.timeIntervalSince1970 - Double(Self.newDays) * 86400
        var out: JSON = [
            "host": device,
            "podcasts": subs.map { podcast($0, errors: errors) }.sorted {
                Self.text($0, "title").localizedCaseInsensitiveCompare(Self.text($1, "title")) == .orderedAscending
            },
            "new": subs.flatMap { episodes($0, since: since) }.filter { PodcastsMerge.bool($0["played"]) != true }
                .sorted { Self.number($0, "published") > Self.number($1, "published") },
            "queue": items.map { told($0, queued) },
            "now": now.map { told($0, queued) } ?? NSNull(),
        ]
        if !page.isEmpty, feed(page) != nil || subscribed(page) {
            var p = podcast(page, errors: errors)
            p["items"] = episodes(page)
            out["page"] = p
        }
        return out
    }

    /// An episode's snapshot by its whole id: from its podcast's feed, else Up Next or what plays
    func find(_ ep: String) throws -> JSON {
        guard PodcastsMerge.isEpisode(ep) else { throw Problem(status: 400, message: "Not an episode") }
        let pid = Self.podcast(of: ep)
        if let doc = feed(pid), let e = (doc["episodes"] as? [JSON])?.first(where: { "\(pid)/\(Self.text($0, "id"))" == ep }) {
            return Self.snapshot(doc, e)
        }
        if let e = (queue + [now].compactMap { $0 }).first(where: { PodcastsMerge.id($0) == ep }) { return e }
        throw Problem(status: 404, message: "That episode isn't here any more")
    }
}
