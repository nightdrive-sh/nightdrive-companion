import Foundation

/// Apple's podcast directory (the iTunes Search API, no key), as Nightdrive's plugins/podcasts/lib/directory.py asks it:
/// podcasts found by words, and one by its Apple address or number. Only those and the country go there. A podcast
/// without a feed (Apple's own paid ones) is left out, as nothing else could play it.
enum PodcastDirectory {
    static let address = "https://itunes.apple.com"
    static let limit = 25

    static func search(_ words: String, country: String) -> URL? {
        url("search", ["media": "podcast", "entity": "podcast", "term": words, "limit": String(limit), "country": country])
    }

    /// The lookup of an Apple Podcasts address or number, or nil when ref is neither
    static func lookup(_ ref: String) -> URL? {
        let s = ref.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "?").first.map(String.init) ?? ""
        let address = "^https?://(podcasts|itunes)\\.apple\\.com/\\S*?/id\\d{1,15}$"
        guard s.range(of: address, options: .regularExpression) != nil
                || s.range(of: "^(id)?\\d{5,15}$", options: .regularExpression) != nil else { return nil }
        return url("lookup", ["id": String(s.reversed().prefix { $0.isNumber }.reversed()), "entity": "podcast"])
    }

    private static func url(_ what: String, _ query: [String: String]) -> URL? {
        var base = address
        #if DEBUG
        // The tests' own directory (tools/podcasts-sim.sh)
        base = UserDefaults.standard.string(forKey: "podcasts.directory") ?? base
        #endif
        var parts = URLComponents(string: "\(base)/\(what)")
        parts?.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return parts?.url
    }

    /// The directory's answer as the page lists it: [{id, title, author, feed, image, genre, count}]
    static func rows(_ data: Data) -> [[String: Any]]? {
        guard let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let results = d["results"] as? [Any] else { return nil }
        var seen = Set<String>()
        return results.compactMap { r in
            guard let r = r as? [String: Any], let given = r["feedUrl"] as? String else { return nil }
            let feed = PodcastAddress.feed(given), id = PodcastAddress.id(given)
            guard !feed.isEmpty, seen.insert(id).inserted else { return nil }
            return ["id": id, "feed": feed, "title": PodcastText.plain(r["collectionName"] as? String, PodcastText.line),
                    "author": PodcastText.plain(r["artistName"] as? String, PodcastText.line),
                    "image": PodcastAddress.web(r["artworkUrl600"] as? String ?? r["artworkUrl100"] as? String),
                    "genre": PodcastText.plain(r["primaryGenreName"] as? String, 80), "count": r["trackCount"] as? Int ?? 0]
        }
    }
}
