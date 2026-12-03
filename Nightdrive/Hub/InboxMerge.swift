import Foundation

/// Two devices' edits of one message.json, merged: the port of Nightdrive's config/inbox/hub_merge.py (the Hub's
/// protocol.md › Apps' rules › inbox, its shared cases tests/cases/inbox_merge.json). Keep the two the same.
///
/// A message is written by its sender (post, update, revert) and marked by the user anywhere (read, archived, a task
/// made from it). Each field is taken from the side that changed it since both last agreed (base); when both did:
/// - the sender's fields (title, body, attachments, actions, …): the side with the newer `updated`, as one whole, so a
///   message's text and its files never come from two different updates;
/// - read and archived_at: the earlier time (read anywhere is read, archived anywhere is archived); but an update
///   makes it news again, so the newer update's null read stands;
/// - made: a task's number wins over none; two numbers, this side's.
/// Fields this version doesn't know follow the sender's rule.
enum InboxMerge {
    static let marks: Set<String> = ["read", "archived_at", "made"]

    /// The merged file, nil when one of them isn't a message (the sync keeps both then)
    static func merge(base: Data, mine: Data, theirs: Data) -> Data? {
        guard let b = InboxJSON(base), let m = InboxJSON(mine), let t = InboxJSON(theirs) else { return nil }
        return message(base: b, mine: m, theirs: t).data
    }

    static func message(base: InboxJSON, mine: InboxJSON, theirs: InboxJSON) -> InboxJSON {
        let mineNews = !InboxJSON.same(mine["updated"], base["updated"])
        let theirsNews = !InboxJSON.same(theirs["updated"], base["updated"])
        // The sender's side: whole from one of them; mine on a tie (Python's (updated, 1) > (updated, 0))
        let content: InboxJSON? = switch (mineNews, theirsNews) {
        case (true, true): (mine.string("updated") ?? "") >= (theirs.string("updated") ?? "") ? mine : theirs
        case (true, false): mine
        case (false, true): theirs
        default: nil
        }
        var keys: [String] = []      // the file's own order, for a readable diff
        for k in mine.keys + theirs.keys + base.keys where !keys.contains(k) { keys.append(k) }
        var out = InboxJSON()
        for k in keys where !marks.contains(k) {
            if let content {
                if content.has(k) { out.set(k, content[k]) }
                continue
            }
            // Neither updated: a field changed on one side only (or the same on both) is that side's
            let m = mine[k], t = theirs[k], b = base[k]
            let v = InboxJSON.same(m, b) ? t : m
            if v != nil || mine.has(k) || theirs.has(k) { out.set(k, v) }
        }
        for k in keys where marks.contains(k) {
            let b = base[k], m = mine[k], t = theirs[k]
            let v: Any? = if InboxJSON.same(m, b) {
                t
            } else if InboxJSON.same(t, b) {
                m
            } else if k == "made" {
                m ?? t
            } else {
                first(m, t)
            }
            out.set(k, v)
        }
        if let content, out.isSet("read"), content["read"] == nil {
            // The newer update made it news again: unread, unless that side read it after its update
            out.set("read", nil)
        }
        return out
    }

    /// The earlier of two times (ISO strings with the same offset sort as text), whichever is set
    static func first(_ a: Any?, _ b: Any?) -> Any? {
        let set = [a, b].compactMap { $0 }.filter { ($0 as? String)?.isEmpty != true }
        guard !set.isEmpty else { return nil }
        let times = set.compactMap { $0 as? String }
        if times.count == set.count { return times.min() }
        return set[0]
    }
}
