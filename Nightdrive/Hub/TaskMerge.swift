import Foundation

/// A task edited on two devices before they synced, merged field by field (Nightdrive's plugins/tasks/lib/merge.py,
/// ported line by line, Nightdrive #3401; the Hub's tests/cases/tasks_merge.json holds both to the same rule).
///
/// merge(base, mine, theirs) takes three versions of one task file: the one both devices last agreed on (base), this
/// device's (mine) and the Hub's (theirs, the one that got there first). A field changed on one side only takes that
/// side's value. A field changed on both sides to different values takes the side whose LAST-MODIFIED is newer (the
/// Hub's on a tie, or when this side doesn't say), and the value that lost is written at the end of the task's notes.
/// A field emptied on one side and edited on the other keeps the edit.
///
/// A field is a property by name, all its lines together, except done: STATUS, COMPLETED and PERCENT-COMPLETE are one.
/// Nested components (a VALARM) are one field. DTSTAMP, LAST-MODIFIED and SEQUENCE are written new. The place in the
/// list (X-APPLE-SORT-ORDER) loses without a line in the notes; the number (X-NIGHTDRIVE-NUMBER) given on two
/// computers keeps the Hub's, quietly.
///
/// No base, or files that aren't the same task: nil, and the caller keeps both.
enum TaskMerge {
    struct Lost: Equatable, Sendable {
        var field: String
        var value: String
        var from: String
    }

    struct Merged: Sendable {
        var text: String
        var lost: [Lost]
    }

    static let groups = ["COMPLETED": "STATUS", "PERCENT-COMPLETE": "STATUS"]
    static let meta: Set<String> = ["DTSTAMP", "LAST-MODIFIED", "SEQUENCE"]
    static let components = "BEGIN"
    static let labels = ["SUMMARY": "Title", "DESCRIPTION": "Notes", "STATUS": "Done", "DUE": "Due", "PRIORITY": "Priority",
                         "DTSTART": "Starts", "CATEGORIES": "Tags", components: "Reminders"]
    static let quiet: Set<String> = ["X-APPLE-SORT-ORDER"]
    static let first: Set<String> = ["X-NIGHTDRIVE-NUMBER"]
    static let other = "another computer"

    /// A field's lines as written (each folded as in the file), or a component's blocks of them
    enum Field: Equatable {
        case props([String])
        case blocks([[String]])
    }

    struct Fields {
        var values: [String: Field] = [:]
        var order: [String] = []
        var meta: [ICSLine] = []
        var end = 0
    }

    static func fields(_ task: VTodo) -> Fields {
        var props: [String: [String]] = [:], blocks: [[String]] = [], block: [String] = []
        var f = Fields(), depth = 0
        var i = task.start + 1
        while i < task.lines.count {
            let line = task.lines[i]
            if depth == 0 && line.name == "END" { break }
            if line.name == "BEGIN" { depth += 1 }
            if depth > 0 {
                block.append(line.description)
                if line.name == "END" {
                    depth -= 1
                    if depth == 0 {
                        blocks.append(block)
                        block = []
                        if !f.order.contains(components) { f.order.append(components) }
                    }
                }
            } else if meta.contains(line.name) {
                f.meta.append(line)
            } else {
                let key = groups[line.name] ?? line.name
                props[key, default: []].append(line.description)
                if !f.order.contains(key) { f.order.append(key) }
            }
            i += 1
        }
        for (k, v) in props { f.values[k] = .props(v) }
        if !blocks.isEmpty { f.values[components] = .blocks(blocks) }
        f.end = i
        return f
    }

    /// When this side was last changed, for the newer-wins rule; nil when it doesn't say
    static func modified(_ task: VTodo) -> Date? {
        for name in ["LAST-MODIFIED", "DTSTAMP"] {
            if let when = task.time(name), !when.isDate { return when.date }
        }
        return nil
    }

    /// Python's str.title(): a letter after one that isn't a letter is a capital, the rest small
    static func title(_ s: String) -> String {
        var out = "", cased = false
        for ch in s {
            if ch.isLetter {
                out += cased ? ch.lowercased() : ch.uppercased()
                cased = true
            } else {
                out.append(ch)
                cased = false
            }
        }
        return out
    }

    /// A field's value as a person reads it in the note
    static func shown(_ key: String, _ value: Field?) -> String {
        switch value {
        case nil: return "none"
        case let .blocks(b): return "\(b.count) reminder\(b.count == 1 ? "" : "s")"
        case let .props(v):
            let lines = v.map(ICSLine.parse)
            if key == "STATUS" {
                let status = lines.first { $0.name == "STATUS" }?.value.uppercased() ?? ""
                return status == "COMPLETED" ? "yes" : "no"
            }
            if key == "DUE" || key == "DTSTART" {
                return ICS.parseTime(lines[0])?.text ?? lines[0].value
            }
            return lines.map { ICS.unescape($0.value) }.joined(separator: ", ")
        }
    }

    enum Side { case mine, theirs }

    /// (value, lost value, lost side) for one field
    static func pick(_ b: Field?, _ m: Field?, _ t: Field?, mineNewer: Bool) -> (Field?, Field?, Side?) {
        if m == t || m == b { return (t, nil, nil) }
        if t == b { return (m, nil, nil) }
        if m == nil { return (t, nil, nil) }        // removed here, edited there: the edit stays
        if t == nil { return (m, nil, nil) }
        return mineNewer ? (m, t, .theirs) : (t, m, .mine)
    }

    static func note(_ lost: [(Lost, Side)], here: String, when: [Side: Date?]) -> String {
        var out: [String] = []
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = ICS.zone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        for (side, who) in [(Side.mine, here), (Side.theirs, other)] {
            let mine = lost.filter { $0.1 == side }
            if mine.isEmpty { continue }
            let stamp = (when[side] ?? nil).map { ", " + f.string(from: $0) } ?? ""
            out.append("Edited on two computers. Not kept from the older edit (\(who)\(stamp)):")
            out += mine.map { "\($0.0.field): \($0.0.value)" }
        }
        return out.joined(separator: "\n")
    }

    static func merge(base: Data?, mine: Data, theirs: Data, here: String = "this device") -> Merged? {
        guard let base, let b = VTodo(data: base), let m = VTodo(data: mine), var t = VTodo(data: theirs),
              Set([b.get("UID"), m.get("UID"), t.get("UID")]).count == 1 else { return nil }
        let bf = fields(b), mf = fields(m), tf = fields(t)
        let when: [Side: Date?] = [.mine: modified(m), .theirs: modified(t)]
        // Newer wins; the Hub's on a tie or when this side doesn't say (it was there first)
        let mineNewer: Bool = {
            guard let mw = when[.mine] ?? nil else { return false }
            guard let tw = when[.theirs] ?? nil else { return true }
            return mw > tw
        }()

        var chosen: [String: Field] = [:], lost: [(Lost, Side)] = []
        let order = tf.order + mf.order.filter { !tf.order.contains($0) }
        for key in order {
            var (value, gone, side) = pick(bf.values[key], mf.values[key], tf.values[key], mineNewer: mineNewer)
            if side != nil && first.contains(key) {
                value = tf.values[key]
                side = nil
            }
            if let value { chosen[key] = value }
            if let side, !quiet.contains(key) {
                lost.append((Lost(field: labels[key] ?? title(key), value: shown(key, gone),
                                  from: side == .mine ? here : other), side))
            }
        }
        if chosen == tf.values && lost.isEmpty {
            return Merged(text: String(decoding: theirs, as: UTF8.self), lost: [])
        }

        // The Hub's file is the frame: its calendar lines and its VTODO's META, with the chosen fields in place
        var own: [ICSLine] = []
        for key in order where key != components {
            if case let .props(v)? = chosen[key] { own += v.map(ICSLine.parse) }
        }
        var nested: [ICSLine] = []
        if case let .blocks(bs)? = chosen[components] { nested = bs.flatMap { $0.map(ICSLine.parse) } }
        t.lines = Array(t.lines[...t.start]) + own + tf.meta + nested + Array(t.lines[tf.end...])
        if !lost.isEmpty {
            let text = note(lost, here: here, when: when)
            let notes = t.get("DESCRIPTION")
            t.put(ICSLine("DESCRIPTION", [], ICS.escape(notes.isEmpty ? text : notes + "\n\n" + text)))
        }
        // touch() adds one to SEQUENCE: from the higher of the two, so the result reads as newer than either side
        let seqs = [m.get("SEQUENCE"), t.get("SEQUENCE")].filter(ICS.isDigits).compactMap { Int($0) }
        t.put(ICSLine("SEQUENCE", [], String(seqs.max() ?? 0)))
        t.touch()
        return Merged(text: t.text, lost: lost.map(\.0))
    }
}
