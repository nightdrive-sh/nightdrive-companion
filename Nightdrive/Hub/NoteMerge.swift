import Foundation

/// A task's note written from a copy that may be old (Nightdrive #4765, #4778): what changed in the file since is merged
/// in by lines. A port of Tasks' `plugins/tasks/lib/note_edit.py` (merge), with its test's cases.
enum NoteMerge {
    private struct Hunk {
        let from: Int, to: Int, side: Int
        let lines: [String]
    }

    /// Line ends as \n, as the page's field gives them
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// `mine` with what changed from `base` to `theirs`. Both adding at the same place (the end) keeps both, mine first.
    /// clash: lines both changed, each in the note in both versions
    static func merge(base: String, mine: String, theirs: String) -> (note: String, clash: Bool) {
        let strip = { (s: String) in plain(s).trimmingCharacters(in: .whitespacesAndNewlines) }
        let base = strip(base), mine = strip(mine), theirs = strip(theirs)
        if theirs == base || theirs == mine { return (mine, false) }
        if mine == base { return (theirs, false) }
        let split = { (s: String) in s.isEmpty ? [] : s.components(separatedBy: "\n") }
        let b = split(base), m = split(mine), t = split(theirs)
        // theirs with lines only added at its end is told as such: a diff may pair the added lines with equal ones above
        let added = t.starts(with: b) ? [Hunk(from: b.count, to: b.count, side: 1, lines: Array(t[b.count...]))]
                                      : hunks(b, t, side: 1)
        var groups: [(from: Int, to: Int, hunks: [Hunk])] = []     // the places of base changed, those that overlap together
        for h in (hunks(b, m, side: 0) + added).sorted(by: { ($0.from, $0.to, $0.side) < ($1.from, $1.to, $1.side) }) {
            if let g = groups.last, h.from < g.to || (g.from == g.to && h.from == g.from && h.to == g.from) {
                groups[groups.count - 1].to = max(g.to, h.to)
                groups[groups.count - 1].hunks.append(h)
            } else {
                groups.append((h.from, h.to, [h]))
            }
        }
        var out: [String] = [], pos = 0, clash = false
        for g in groups {
            out += b[pos..<g.from]
            pos = g.to
            if Set(g.hunks.map(\.side)).count == 1 {
                out += g.hunks.flatMap(\.lines)
                continue
            }
            let ours = version(b, g.from, g.to, g.hunks.filter { $0.side == 0 })
            let other = version(b, g.from, g.to, g.hunks.filter { $0.side == 1 })
            out += ours
            if ours != other {
                out += g.from == g.to ? other : other.filter { !ours.contains($0) }
                clash = clash || g.from != g.to
            }
        }
        return ((out + b[pos...]).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), clash)
    }

    private static func hunks(_ base: [String], _ new: [String], side: Int) -> [Hunk] {
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in new.difference(from: base) {
            switch change {
            case .remove(let at, _, _): removed.insert(at)
            case .insert(let at, _, _): inserted.insert(at)
            }
        }
        var out: [Hunk] = [], i = 0, j = 0
        while i < base.count || j < new.count {
            let from = i, start = j
            while removed.contains(i) { i += 1 }
            while inserted.contains(j) { j += 1 }
            if i > from || j > start {
                out.append(Hunk(from: from, to: i, side: side, lines: Array(new[start..<j])))
            } else {
                i += 1
                j += 1
            }
        }
        return out
    }

    /// One side's lines for base's from to to
    private static func version(_ b: [String], _ from: Int, _ to: Int, _ hunks: [Hunk]) -> [String] {
        var out: [String] = [], at = from
        for h in hunks {
            out += b[at..<h.from] + h.lines
            at = h.to
        }
        return out + b[at..<to]
    }
}
