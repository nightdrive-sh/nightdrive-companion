import Foundation

/// The page's Podcasts view in the app (Nightdrive #5741, Companion's protocol.md › Podcasts): `/api/podcasts…` is
/// answered here, from the app's own copy (PodcastsCopy), the computer on or off and with or without a Hub. With one, its
/// service fetches the feeds and it carries everything between the devices; without one, the app fetches them itself and
/// its podcasts are its own.
@MainActor
enum PodcastsAPI {
    static let copy = PodcastsCopy(root: HubService.shared.engine.folder.files(PodcastsRule.collection),
                                   looks: PodcastDownloads.folder.appendingPathComponent("feeds", isDirectory: true),
                                   device: HubService.shared.engine.folder.device)
    static let change = PodcastsCopy.Change(
        write: { path, data, was in
            try await HubService.shared.engine.write(PodcastsRule.collection, path, data, base: was, new: was == nil)
        },
        remove: { path in await HubService.shared.engine.remove(PodcastsRule.collection, path) })
    /// The page hears that the lists changed
    static var changed: () -> Void = {}

    private static let every: TimeInterval = 3600       // a feed this device fetches itself is fetched again after this
    private static let together = 4
    private static var fetching = false
    private static let retry: TimeInterval = 300        // … and one that didn't answer at all, after this
    private static var next: [String: Date] = [:]       // {podcast: not before this}, those that failed: the page asks often
    private static var errors: [String: String] = [:]   // {podcast: why its feed failed}, as this device fetched it

    /// At the app's start: the downloads taken in, the network watched
    static func start() {
        PodcastNet.changed = { PodcastDownloads.shared.follow(); changed() }
        PodcastNet.watch()
        PodcastDownloads.shared.start()
    }

    /// A sync brought something (PodcastsRule)
    static func pulled() {
        PodcastPlayer.shared.pulled()
        PodcastDownloads.shared.follow()
        changed()
    }

    /// Before a place is gone on from with the app in the background, or just opened: another device may have played it
    /// further, and the place written here at the start, the later of the two, would take that away everywhere. A Hub
    /// that doesn't answer in `patience` isn't waited for: then what is here is all there is
    static func fresh() async {
        let engine = HubService.shared.engine
        guard HubService.shared.hubURL != nil, PodcastNet.reach != .none, await !engine.upToDate else { return }
        await withCheckedContinuation { (go: CheckedContinuation<Void, Never>) in
            let once = Once()
            once.action = { go.resume() }
            Task { await engine.sync(only: PodcastsRule.collection); once.run() }
            Task { try? await Task.sleep(for: patience); once.run() }
        }
    }
    private static let patience: Duration = .seconds(2)

    static func handles(path: String) -> Bool { path == "/api/podcasts" || path.hasPrefix("/api/podcasts/") }

    static func answer(method: String, path: String, query: String?, body: Data?) async -> InboxAPI.Answer {
        let items = query.flatMap { URLComponents(string: "?" + $0.replacingOccurrences(of: "+", with: "%20"))?.queryItems } ?? []
        let q = { (name: String) in items.first { $0.name == name }?.value ?? "" }
        do {
            switch (method, path) {
            case ("GET", "/api/podcasts"):
                Task { await refresh() }
                return json(200, await view(page: q("page")))
            case ("GET", "/api/podcasts/search"): return json(200, ["found": try await search(q("q"))])
            case ("GET", "/api/podcasts/look"): return json(200, ["id": try await look(q("of"))])
            case ("GET", "/api/podcasts/cover"):
                let of = q("of")
                guard let data = await PodcastCovers.shared.cover(of, local: copy.isLocalPicture(of)) else {
                    return json(404, ["error": "No picture"])
                }
                return .init(status: 200, body: data, type: "image/jpeg", headers: ["Cache-Control": "private, max-age=86400"])
            case ("POST", "/api/podcasts/act"):
                guard let body, let fields = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                    return json(400, ["error": "The body isn't JSON"])
                }
                try await act(fields)
                PodcastDownloads.shared.follow()
                return json(200, ["ok": true])
            default: return json(404, ["error": "Not found"])
            }
        } catch let p as PodcastsCopy.Problem {
            return json(p.status, ["error": p.message])
        } catch {
            return json(502, ["error": error.localizedDescription])
        }
    }

    private static func view(page: String) async -> [String: Any] {
        let copy = copy
        // Off the main actor: a first look reads every feed
        var got = await Task.detached { Box(copy.view(page: page)) }.value.value
        if !copy.hubFetches(), let list = got["podcasts"] as? [[String: Any]] {
            got["podcasts"] = list.map { p in
                var p = p
                if let why = errors[p["id"] as? String ?? ""] { p["error"] = why }
                return p
            }
        }
        got["downloads"] = PodcastDownloads.shared.have
        got["coming"] = PodcastDownloads.shared.coming
        got["settings"] = PodcastSettings.json
        got["offline"] = PodcastNet.reach == .none
        got["sync"] = TasksAPI.sync(PodcastsRule.collection)
        got["fetching"] = fetching
        return got
    }

    // MARK: Finding one

    private static func search(_ words: String) async throws -> [[String: Any]] {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 300,
              let url = PodcastDirectory.search(text, country: Locale.current.region?.identifier ?? "US") else { return [] }
        return try await directory(url).map { r in
            r.merging(["subscribed": copy.subscribed(r["id"] as? String ?? "")]) { _, new in new }
        }
    }

    private static func directory(_ url: URL) async throws -> [[String: Any]] {
        let data = try await PodcastNet.data(url.absoluteString, limit: 4 << 20, local: isTest)
        guard let rows = PodcastDirectory.rows(data) else {
            throw PodcastNet.Problem(message: "Apple's directory gave an answer that can't be read: try again")
        }
        return rows
    }

    private static var isTest: Bool {
        #if DEBUG
        UserDefaults.standard.string(forKey: "podcasts.directory") != nil
        #else
        false
        #endif
    }

    /// A podcast's feed by its id when it is known here, its feed's address, or its Apple address or number: read now, so
    /// that its page shows before it is subscribed to. Its id
    private static func look(_ ref: String) async throws -> String {
        if PodcastsMerge.isID(ref), copy.feed(ref) != nil, copy.subscribed(ref) || copy.lookAge(ref) ?? .infinity < every { return ref }
        var address = PodcastsMerge.isID(ref) ? copy.address(ref) : ref
        var found: [String: Any]?
        if let apple = PodcastDirectory.lookup(address) {
            found = try await directory(apple).first
            guard let feed = found?["feed"] as? String else {
                throw PodcastsCopy.Problem(status: 404, message: "Apple's directory has no podcast there with a feed")
            }
            address = feed
        }
        do {
            var doc = try await fetch(address)
            if doc["image"] as? String == "", let image = found?["image"] { doc["image"] = image }
            try copy.keepLook(doc)
            return doc["id"] as? String ?? ""
        } catch {
            // No network, or a feed that is gone: as it was when last looked at (Undo of Unsubscribe gives its address)
            let pid = PodcastsMerge.isID(ref) ? ref : PodcastAddress.id(PodcastAddress.feed(address))
            guard copy.feed(pid) != nil else { throw error }
            return pid
        }
    }

    /// The feed at an address the user gave or subscribed to: on their local network too, when the address says so itself
    private static func fetch(_ address: String) async throws -> [String: Any] {
        let feed = PodcastAddress.feed(address)
        guard !feed.isEmpty, let host = URL(string: feed)?.host else {
            throw PodcastsCopy.Problem(status: 400, message: "That isn't a web address")
        }
        let data = try await PodcastNet.data(feed, limit: PodcastNet.feedMax, local: PodcastAddress.isLocal(host: host))
        return try await Task.detached { Box(try PodcastFeed.parse(data, address: feed)) }.value.value
    }

    /// The subscriptions' feeds, where no Hub fetches them: those fetched over an hour ago, or all of them (`now`)
    static func refresh(now: Bool = false) async {
        guard !fetching, !(HubService.shared.hubURL != nil && copy.hubFetches()), PodcastNet.reach != .none else { return }
        let due = copy.ids("subs").filter { now || copy.lookAge($0) ?? .infinity > every && next[$0] ?? .distantPast < Date() }
        guard !due.isEmpty else { return }
        fetching = true
        changed()
        var left = due[...]
        while !left.isEmpty {
            let some = left.prefix(together)
            left = left.dropFirst(together)
            await withTaskGroup(of: Void.self) { group in
                for pid in some { group.addTask { await refreshOne(pid) } }
            }
        }
        fetching = false
        changed()
    }

    private static func refreshOne(_ pid: String) async {
        do {
            try copy.keepLook(try await fetch(copy.address(pid)))
            errors[pid] = nil
            next[pid] = nil
        } catch {
            let offline = (error as? PodcastNet.Problem)?.offline == true
            next[pid] = Date().addingTimeInterval(offline ? retry : every)
            if !offline { errors[pid] = error.localizedDescription }
        }
    }

    // MARK: Changes

    private static func act(_ f: [String: Any]) async throws {
        let ep = f["episode"] as? String ?? "", pid = f["podcast"] as? String ?? "", at = f["at"] as? Int
        // An episode of a podcast looked at elsewhere (a queue's, an undo's): its feed first
        if PodcastsMerge.isEpisode(ep), let feed = f["feed"] as? String, (try? copy.find(ep)) == nil { _ = try await look(feed) }
        switch f["do"] as? String {
        case "subscribe":
            let id = try await look(pid)
            if let doc = copy.feed(id) { try await copy.subscribe(doc, change) }
        case "unsubscribe": try await copy.unsubscribe(pid, change)
        case "queue": try await copy.queueAdd(ep, at: at, change)
        case "unqueue": try await copy.queueRemove(ep, change)
        case "move": try await copy.queueMove(ep, to: at ?? 1, change)
        case "played":
            if PodcastPlayer.shared.id == ep { await PodcastPlayer.shared.leave() }
            try await copy.setPlayed(ep, true, change)
        case "unplayed": if await !PodcastPlayer.shared.put(ep, at: 0) { try await copy.setPlayed(ep, false, change) }
        case "place":
            let to = PodcastsMerge.number(f["to"]) ?? 0
            if await !PodcastPlayer.shared.put(ep, at: to) { try await copy.setPlace(ep, to, change) }
        case "download": PodcastDownloads.shared.add(ep)
        case "undownload": PodcastDownloads.shared.drop(ep)
        case "settings":
            PodcastSettings.set(f)
            PodcastPlayer.shared.settingsChanged()
        case "fetch":
            if copy.hubFetches() { HubService.shared.syncNow() } else { await refresh(now: true) }
        default: throw PodcastsCopy.Problem(status: 400, message: "No such request")
        }
    }

    private static func json(_ status: Int, _ value: [String: Any]) -> InboxAPI.Answer {
        InboxAPI.Answer(status: status, body: (try? JSONSerialization.data(withJSONObject: value)) ?? Data("{}".utf8))
    }
}

/// A JSON object handed from a read's task to the main actor, which alone uses it from then on
private struct Box: @unchecked Sendable {
    let value: [String: Any]
    init(_ value: [String: Any]) { self.value = value }
}
