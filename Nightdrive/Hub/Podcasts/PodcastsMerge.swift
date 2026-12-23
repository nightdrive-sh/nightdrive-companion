import Foundation

/// Podcasts' files edited on two devices, made into one (the Hub's docs/podcasts.md, Nightdrive #5739): the port of
/// Nightdrive's plugins/podcasts/lib/merge.py. The Hub's tests/cases/podcasts_merge.json holds both to the rule: change
/// them together.
///
/// - places/ (how far an episode is, whether it was heard), now.json (what plays) and fetcher.json: the one changed last
///   wins whole, by `at`. A device writes `at` later than any it has seen there (stamp), so its clock being behind
///   loses nothing that was done after.
/// - queue.json (Up Next): the order of the side changed last. What either side added stays, what either took away goes.
/// - subs/: the Hub's, with the time it was first added. feeds/: the Hub's.
enum PodcastsMerge {
    typealias JSON = [String: Any]

    static let queue = "queue.json", now = "now.json", fetcher = "fetcher.json"
    static let queueMax = 500

    // MARK: The files' names

    static func isID(_ s: some StringProtocol) -> Bool {
        s.utf8.count == 16 && s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    /// `<podcast>/<episode>`: it becomes a file's name, so nothing else passes for one
    static func isEpisode(_ s: String) -> Bool {
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { isID($0) }
    }

    enum Kind { case queue, now, fetcher, sub, feed, place }

    static func kind(_ path: String) -> Kind? {
        switch path {
        case queue: return .queue
        case now: return .now
        case fetcher: return .fetcher
        default: break
        }
        guard path.hasSuffix(".json") else { return nil }
        let parts = path.dropLast(5).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.dropFirst().allSatisfy({ isID($0) }) else { return nil }
        switch (parts[0], parts.count) {
        case ("subs", 2): return .sub
        case ("feeds", 2): return .feed
        case ("places", 3): return .place
        default: return nil
        }
    }

    // MARK: Reading and writing

    static func dump(_ doc: JSON) -> Data {
        var data = (try? JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys, .withoutEscapingSlashes]))
            ?? Data("{}".utf8)
        data.append(0x0a)
        return data
    }

    /// The number, when v is one a time or a place can be (true and false aren't)
    static func number(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        return d >= 0 && d < 1e15 ? d : nil
    }

    static func bool(_ v: Any?) -> Bool? {
        guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.boolValue
    }

    /// Whether e is an episode as Up Next and now.json keep it: enough to show and play it without its feed
    static func isSnapshot(_ e: Any) -> Bool {
        guard let e = e as? JSON, let id = e["id"] as? String else { return false }
        return isEpisode(id) && e["title"] is String && e["url"] is String
    }

    /// The file's content when it is what path should hold, else nil: such a file is neither sent nor taken
    static func parse(_ path: String, _ data: Data) -> JSON? {
        guard let kind = kind(path), let d = (try? JSONSerialization.jsonObject(with: data)) as? JSON else { return nil }
        let good: Bool
        switch kind {
        case .queue:
            good = number(d["at"]) != nil && (d["items"] as? [Any])?.allSatisfy(isSnapshot) == true
        case .now:
            good = number(d["at"]) != nil && (d["episode"] == nil || d["episode"] is NSNull || isSnapshot(d["episode"]!))
        case .fetcher:
            good = number(d["at"]) != nil && d["by"] is String && (d["errors"] == nil || d["errors"] is JSON)
        case .place:
            good = number(d["at"]) != nil && number(d["place"]) != nil && bool(d["played"]) != nil
                && d["id"] as? String == String(path.dropFirst("places/".count).dropLast(5))
        case .sub:
            good = d["feed"] is String && d["title"] is String && number(d["added"]) != nil
        case .feed:
            good = d["id"] as? String == String(path.dropFirst("feeds/".count).dropLast(5)) && d["title"] is String
                && (d["episodes"] as? [Any])?.allSatisfy { e in
                    guard let e = e as? JSON, let id = e["id"] as? String else { return false }
                    return isID(id) && e["url"] is String && e["title"] is String && number(e["published"]) != nil
                } == true
        }
        return good ? d : nil
    }

    // MARK: Merging

    /// The `at` of a change made now (ms), over a file whose `at` was seen
    static func stamp(_ now: Date, _ seen: Any?) -> Int {
        max(Int(now.timeIntervalSince1970 * 1000), number(seen).map { Int($0) + 1 } ?? 0)
    }

    /// The one changed last. At the same moment: heard before not heard, then the further one, then the Hub's, so that
    /// every device picks the same
    private static func mineIsLater(_ mine: JSON, _ theirs: JSON) -> Bool {
        func rank(_ d: JSON) -> [Double] {
            [number(d["at"]) ?? 0, bool(d["played"]) == true ? 1 : 0, number(d["place"]) ?? 0]
        }
        for (m, t) in zip(rank(mine), rank(theirs)) where m != t { return m > t }
        return false
    }

    private static func items(_ d: JSON?) -> [JSON] { d?["items"] as? [JSON] ?? [] }
    static func id(_ e: JSON) -> String { e["id"] as? String ?? "" }

    /// base: the version both last agreed on, or nil (then nothing counts as taken away)
    private static func mergeQueue(_ base: JSON?, _ mine: JSON, _ theirs: JSON) -> JSON {
        let mineLeads = number(mine["at"]) ?? 0 > number(theirs["at"]) ?? 0
        let lead = mineLeads ? mine : theirs, other = mineLeads ? theirs : mine
        let was = Set(items(base).map(id)), has = Set(items(other).map(id)), inLead = Set(items(lead).map(id))
        var out: [JSON] = [], ids = Set<String>()
        for e in items(lead) where !ids.contains(id(e)) && (has.contains(id(e)) || !was.contains(id(e))) {
            out.append(e)
            ids.insert(id(e))
        }
        var after: String?          // the episode before it in the other's order that is here too
        for e in items(other) {
            if !ids.contains(id(e)), !was.contains(id(e)), !inLead.contains(id(e)) {
                let at = out.firstIndex { id($0) == after }.map { $0 + 1 } ?? 0
                out.insert(e, at: at)
                ids.insert(id(e))
            }
            if ids.contains(id(e)) { after = id(e) }
        }
        var d = other.merging(lead) { _, l in l }
        d["items"] = Array(out.prefix(queueMax))
        return d
    }

    static func same(_ a: JSON, _ b: JSON) -> Bool { (a as NSDictionary).isEqual(to: b) }

    /// nil: this side isn't such a file, and is kept aside. The Hub's broken: this side's goes over it
    static func merge(_ path: String, base: Data?, mine: Data, theirs: Data) -> Data? {
        guard let kind = kind(path), let m = parse(path, mine) else { return nil }
        guard let t = parse(path, theirs) else { return mine }
        let d: JSON
        switch kind {
        case .place, .now, .fetcher: return mineIsLater(m, t) ? mine : theirs
        case .queue: d = mergeQueue(base.flatMap { parse(path, $0) }, m, t)
        case .sub:
            var s = m.merging(t) { _, theirs in theirs }
            s["added"] = number(m["added"]) ?? 0 < number(t["added"]) ?? 0 ? m["added"] : t["added"]
            d = s
        case .feed: return theirs
        }
        return same(d, t) ? theirs : same(d, m) ? mine : dump(d)
    }
}
