import Foundation

/// What a person does with podcasts on this device: subscribing, Up Next, how far an episode is, what plays. The same
/// rules as Nightdrive's plugins/podcasts/lib/changes.py; each change goes into the copy, which the sync sends.
extension PodcastsCopy {
    /// path's file with these fields, changed now, over what is there. Returns its `at`
    @discardableResult
    private func change(_ path: String, _ fields: JSON, _ c: Change) async throws -> Int {
        let was = data(path), old = was.flatMap { PodcastsMerge.parse(path, $0) } ?? [:]
        var doc = old.merging(fields) { _, new in new }
        let at = PodcastsMerge.stamp(Date(), old["at"])
        doc["v"] = 1
        doc["by"] = device
        doc["at"] = at
        try await c.write(path, PodcastsMerge.dump(doc), was)
        return at
    }

    /// secs: the episode's length when it is known better than its feed says (the player's). Returns the change's `at`
    @discardableResult
    func setPlace(_ ep: String, _ seconds: Double, played: Bool = false, secs: Double = 0, _ c: Change) async throws -> Int {
        guard PodcastsMerge.isEpisode(ep) else { throw Problem(status: 400, message: "Not an episode") }
        // A decimal: 12.3 as a Double is written 12.300000000000001
        let place = NSDecimalNumber(string: String(format: "%.1f", max(0, seconds)), locale: Locale(identifier: "en_US_POSIX"))
        var fields: JSON = ["id": ep, "place": place, "played": played]
        if secs >= 1 { fields["secs"] = Int(secs.rounded()) }
        return try await change("places/\(ep).json", fields, c)
    }

    private func setQueue(_ items: [JSON], _ c: Change) async throws {
        guard items.map(PodcastsMerge.id) != queue.map(PodcastsMerge.id) else { return }
        guard items.count <= PodcastsMerge.queueMax else {
            throw Problem(status: 409, message: "Up Next is full (\(PodcastsMerge.queueMax) episodes)")
        }
        try await change(PodcastsMerge.queue, ["items": items], c)
    }

    private func setNow(_ snap: JSON?, _ c: Change) async throws {
        try await change(PodcastsMerge.now, ["episode": snap ?? NSNull()], c)
    }

    // MARK: Subscriptions

    /// doc: the podcast's feed, looked at first: an address that isn't a podcast's is said so now, not by the Hub later
    func subscribe(_ doc: JSON, _ c: Change) async throws {
        guard let pid = doc["id"] as? String, let feed = doc["feed"] as? String, PodcastsMerge.isID(pid), !subscribed(pid) else { return }
        try await c.write("subs/\(pid).json", PodcastsMerge.dump([
            "v": 1, "id": pid, "feed": feed, "title": doc["title"] ?? "", "author": doc["author"] ?? "", "image": doc["image"] ?? "",
            "added": Int(Date().timeIntervalSince1970)]), nil)
    }

    /// What was heard and how far stays, and so do its episodes in Up Next: subscribing again goes on from there
    func unsubscribe(_ pid: String, _ c: Change) async throws {
        guard PodcastsMerge.isID(pid), subscribed(pid) else { throw Problem(status: 404, message: "Not subscribed to") }
        // Its page may be open: it goes on showing, and can subscribe again
        if look(pid) == nil, let doc = feed(pid) { try keepLook(doc) }
        await c.remove("subs/\(pid).json")
        if data("feeds/\(pid).json") != nil { await c.remove("feeds/\(pid).json") }
    }

    // MARK: Up Next

    /// at: its place, 1 the first (an undo puts one back where it was); nil: the last
    func queueAdd(_ ep: String, at: Int? = nil, _ c: Change) async throws {
        let snap = try find(ep)
        var rest = queue.filter { PodcastsMerge.id($0) != ep }
        rest.insert(snap, at: at.map { min(max(0, $0 - 1), rest.count) } ?? rest.count)
        try await setQueue(rest, c)
    }

    func queueRemove(_ ep: String, _ c: Change) async throws {
        try await setQueue(queue.filter { PodcastsMerge.id($0) != ep }, c)
    }

    /// to: its new place, 1 the first
    func queueMove(_ ep: String, to: Int, _ c: Change) async throws {
        guard let snap = queue.first(where: { PodcastsMerge.id($0) == ep }) else {
            throw Problem(status: 404, message: "It isn't in Up Next any more")
        }
        var rest = queue.filter { PodcastsMerge.id($0) != ep }
        rest.insert(snap, at: min(max(0, to - 1), rest.count))
        try await setQueue(rest, c)
    }

    // MARK: Listening

    /// Heard: out of Up Next, and no longer what plays. Not heard: from its beginning
    func setPlayed(_ ep: String, _ heard: Bool, _ c: Change) async throws {
        try await setPlace(ep, 0, played: heard, c)
        if heard {
            try await queueRemove(ep, c)
            if now.map(PodcastsMerge.id) == ep { try await setNow(nil, c) }
        }
    }

    /// ep plays now (the player calls this as it starts one): out of Up Next, and one half heard before it goes first
    /// there, unless it was only a listen to a podcast not subscribed to. Returns its snapshot
    @discardableResult
    func start(_ ep: String, _ c: Change) async throws -> JSON {
        let snap = try find(ep), was = now
        var items = queue.filter { PodcastsMerge.id($0) != ep }
        if let was, PodcastsMerge.id(was) != ep {
            let id = PodcastsMerge.id(was), p = place(id)
            if PodcastsMerge.number(p["place"]) ?? 0 > 0, PodcastsMerge.bool(p["played"]) != true, subscribed(Self.podcast(of: id)) {
                items = [was] + items.filter { PodcastsMerge.id($0) != id }
            }
        }
        try await setQueue(Array(items.prefix(PodcastsMerge.queueMax)), c)
        if PodcastsMerge.bool(place(ep)["played"]) == true { try await setPlace(ep, 0, c) }
        // Also when it was this one already: another device may have started another since, which a sync is yet to bring
        try await setNow(snap, c)
        return snap
    }
}
