import Foundation

/// A podcast's feed (RSS 2.0 with Apple's itunes: tags) read on this device: one looked at before it is subscribed to, and
/// the subscriptions' where no Hub fetches them. The file it makes has the fields of the Hub's feeds/<podcast>.json
/// (docs/podcasts.md) and the same ids, so that an episode heard from here is the same one everywhere.
///
/// The XML is anyone's: no entity of the feed's own is resolved, each text is cut, and only the newest episodes are kept.
final class PodcastFeed: NSObject, XMLParserDelegate {
    typealias JSON = [String: Any]

    struct Problem: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static let most = 300                       // the newest kept
    private static let raw = 16 * 1024          // characters read of any one text before it is cut
    private static let media = try! NSRegularExpression(pattern: "\\.(mp3|m4a|m4b|aac|ogg|oga|opus|flac|wav|mp4|m4v|mov)$",
                                                        options: .caseInsensitive)
    private static let itunes = "http://www.itunes.com/dtds/podcast-1.0.dtd"
    private static let content = "http://purl.org/rss/1.0/modules/content/"
    private static let wanted: Set<String> = ["title", "itunes:title", "description", "itunes:summary", "content:encoded", "link", "guid",
                                              "pubDate", "itunes:duration", "itunes:author", "managingEditor"]

    private let base: String
    private var path: [String] = []
    private var channel: [String: String] = [:]
    private var item: [String: String]?
    private var enclosures: [[String: String]] = []
    private var key = "", depth = 0, text = ""
    private var found: [JSON] = []
    /// An address without its ?part, hashed: the one whole address with it, or "" for several
    private var bare: [String: String] = [:]
    private var refused: String?

    private init(base: String) { self.base = base }

    /// The feed's bytes, got from `address`, as the podcast's file
    static func parse(_ data: Data, address: String) throws -> JSON {
        let url = PodcastAddress.feed(address)
        var (r, ok) = read(data, url)
        if !ok, r.refused == nil { (r, ok) = read(mended(data), url) }
        if let why = r.refused { throw Problem(message: why) }
        guard ok, !(r.found.isEmpty && (r.channel["title"] ?? "").isEmpty) else {
            throw Problem(message: "That isn't a podcast's feed that can be read.")
        }
        let c = r.channel
        let image = c["itunes:image"] ?? c["image:url"] ?? ""
        return ["v": 1, "id": PodcastAddress.id(url), "feed": url,
                "title": nonempty(PodcastText.plain(c["title"], PodcastText.line)) ?? URL(string: url)?.host ?? url,
                "author": PodcastText.plain(c["itunes:author"] ?? c["managingEditor"], PodcastText.line),
                "about": PodcastText.plain(c["description"] ?? c["itunes:summary"], PodcastText.about, lines: true),
                "image": PodcastAddress.joined(url, image), "link": PodcastAddress.web(c["link"]), "episodes": r.episodes()]
    }

    private static func nonempty(_ s: String) -> String? { s.isEmpty ? nil : s }

    private static func read(_ data: Data, _ base: String) -> (PodcastFeed, Bool) {
        let r = PodcastFeed(base: base), p = XMLParser(data: data)
        p.shouldProcessNamespaces = true
        p.shouldResolveExternalEntities = false
        p.delegate = r
        return (r, p.parse())
    }

    /// A feed that isn't well-formed XML for its & (AT&T, &nbsp;): those as XML takes them
    private static func mended(_ data: Data) -> Data {
        guard data.count <= 8 << 20 else { return data }
        let s = String(decoding: data, as: UTF8.self)
        var out = "", rest = s[...]
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            rest = after
            guard let end = after.prefix(12).firstIndex(of: ";") else { out += "&amp;"; continue }
            let name = after[..<end]
            if name.hasPrefix("#") || ["amp", "lt", "gt", "quot", "apos"].contains(String(name)) {
                out += "&"
            } else if let ch = PodcastText.entity(name) {
                out += ch
                rest = after[after.index(after: end)...]
            } else {
                out += "&amp;"
            }
        }
        return Data((out + rest).utf8)
    }

    // MARK: XMLParser

    private func refuse(_ parser: XMLParser, _ why: String) {
        refused = refused ?? why
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        refuse(parser, "That feed can't be read: it declares entities of its own.")
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String]) {
        let ns = (namespaceURI ?? "").lowercased()
        let tag = ns.isEmpty ? name : ns == Self.itunes ? "itunes:" + name : ns == Self.content ? "content:" + name : ""
        path.append(tag)
        if path.count > 50 { return refuse(parser, "That isn't a podcast's feed.") }
        if path.count == 1, tag != "rss" {
            return refuse(parser, name.lowercased() == "html" ? "That is a web page, not a podcast's feed." : "That isn't a podcast's feed.")
        }
        guard key.isEmpty, path.count < 2 || path[1] == "channel" else { return }
        if path == ["rss", "channel", "item"] {
            item = [:]
            enclosures = []
            return
        }
        if path.count == (item == nil ? 3 : 4), !tag.isEmpty {
            if tag == "itunes:image" {
                keep("itunes:image", attributes["href"] ?? "")
            } else if tag == "enclosure", item != nil, enclosures.count < 10 {
                enclosures.append(attributes)
            } else if Self.wanted.contains(tag) {
                (key, depth, text) = (tag, path.count, "")
            }
        } else if item == nil, path == ["rss", "channel", "image", "url"] {
            (key, depth, text) = ("image:url", 4, "")
        }
    }

    /// The first of a name that says something
    private func keep(_ key: String, _ value: String) {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.isEmpty else { return }
        if item != nil {
            if item?[key] == nil { item?[key] = v }
        } else if channel[key] == nil {
            channel[key] = v
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if !key.isEmpty, text.utf8.count < Self.raw { text += string }
    }

    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        if !key.isEmpty, text.utf8.count < Self.raw { text += String(decoding: block, as: UTF8.self) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if !key.isEmpty, path.count == depth {
            let k = key
            key = ""
            keep(k, text)
        } else if path == ["rss", "channel", "item"] {
            if let item, let e = episode(item) { found.append(e) }
            if found.count >= 4 * Self.most { found = Self.newest(found) }
            item = nil
        }
        if !path.isEmpty { path.removeLast() }
    }

    // MARK: Its episodes

    /// The item's episode, or nil: one without a file to play (a text post) is no episode
    private func episode(_ it: [String: String]) -> JSON? {
        var file: (url: String, type: String, size: Int)?
        for e in enclosures {
            let url = PodcastAddress.joined(base, e["url"]), type = (e["type"] ?? "").lowercased()
            guard !url.isEmpty else { continue }
            let path = String(url.split(separator: "?")[0])
            if type.hasPrefix("audio/") || type.hasPrefix("video/")
                || Self.media.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil {
                file = (url, type, Int((e["length"] ?? "").trimmingCharacters(in: .whitespaces)) ?? 0)
                break
            }
        }
        guard let file else { return nil }
        var e: JSON = ["title": Self.nonempty(PodcastText.plain(it["title"] ?? it["itunes:title"], PodcastText.line)) ?? "Untitled",
                       "about": PodcastText.plain(it["description"] ?? it["itunes:summary"] ?? it["content:encoded"], PodcastText.about, lines: true),
                       "published": PodcastText.when(it["pubDate"]), "secs": PodcastText.seconds(it["itunes:duration"]),
                       "url": file.url, "type": String(file.type.prefix(80)), "size": max(0, file.size),
                       "image": PodcastAddress.joined(base, it["itunes:image"]), "link": PodcastAddress.web(it["link"])]
        if let guid = it["guid"] {
            e["id"] = PodcastAddress.hash(guid)
        } else {            // by its file, settled in episodes(), once all of the feed's are known
            let id = PodcastAddress.hash(file.url), b = PodcastAddress.hash(String(file.url.split(separator: "?")[0]))
            e["id"] = id
            e["bare"] = b
            if bare[b, default: id] != id { bare[b] = "" } else { bare[b] = id }
        }
        return e
    }

    /// The newest, each with its id: the hash of its guid, or without one of its file's address without the ?part (often
    /// a token, new on every fetch), or the whole address where the feed has several that differ only there
    private func episodes() -> [JSON] {
        Self.newest(Self.newest(found).map { e in
            var e = e
            if let b = e.removeValue(forKey: "bare") as? String, bare[b]?.isEmpty == false { e["id"] = b }
            return e
        })
    }

    private static func newest(_ list: [JSON]) -> [JSON] {
        var seen = Set<String>()
        let order = list.enumerated().sorted { a, b in
            let x = a.element["published"] as? Int ?? 0, y = b.element["published"] as? Int ?? 0
            return x != y ? x > y : a.offset < b.offset     // the feed's own order within a moment
        }
        return Array(order.map(\.element).filter { seen.insert($0["id"] as? String ?? "").inserted }.prefix(most))
    }
}
