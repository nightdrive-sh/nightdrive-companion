import Foundation

/// A VTODO in an .ics file, read and written as Nightdrive's Tasks does (its plugins/tasks/lib/ics.py, ported line by
/// line, Nightdrive #3401): one task per file, kept as its lines, so what the app doesn't know (a VALARM, an RRULE, an
/// app's own X- fields, the calendar's VTIMEZONE, Nightdrive's X-NIGHTDRIVE-* and RELATED-TO) is written back as it
/// came. The app only changes the properties it sets.
///
/// Text is handled by Unicode scalars, not Characters, as Python handles code points: "\r\n" is one Character in
/// Swift, and a line's octets are counted the same way on both sides.
struct ICSParam: Equatable, Sendable {
    var key: String
    var value: String
}

/// One content line: NAME;PARAM=VALUE:value, the value still escaped as in the file
struct ICSLine: Equatable, Sendable, CustomStringConvertible {
    static let fold = 75        // octets a content line may take before it is folded

    var name: String
    var params: [ICSParam]
    var value: String

    init(_ name: String, _ params: [ICSParam] = [], _ value: String = "") {
        self.name = name.uppercased()
        self.params = params
        self.value = value
    }

    func param(_ key: String) -> String? {
        params.first { $0.key == key }?.value
    }

    /// The value starts at the first colon outside a quoted parameter
    static func parse(_ text: String) -> ICSLine {
        let s = Array(text.unicodeScalars)
        var quoted = false, cut = s.count
        for (i, ch) in s.enumerated() {
            if ch == "\"" { quoted.toggle() } else if ch == ":" && !quoted { cut = i; break }
        }
        let head = Array(s[..<cut])
        let value = cut < s.count ? ICS.string(s[(cut + 1)...]) : ""
        // The head's parts between semicolons, a quoted part whole (ics.py's findall)
        var parts: [String] = [], cur: [Unicode.Scalar] = [], q = false
        for ch in head {
            if ch == "\"" {
                q.toggle()
                cur.append(ch)
            } else if ch == ";" && !q {
                if !cur.isEmpty { parts.append(ICS.string(cur)) }
                cur = []
            } else {
                cur.append(ch)
            }
        }
        if !cur.isEmpty { parts.append(ICS.string(cur)) }
        var params: [ICSParam] = []
        for p in parts.dropFirst() {
            let (k, v) = ICS.partition(p, "=")
            let key = k.uppercased(), val = ICS.strip(v, "\"")
            if let i = params.firstIndex(where: { $0.key == key }) { params[i].value = val } else {
                params.append(ICSParam(key: key, value: val))
            }
        }
        return ICSLine(parts.first ?? ICS.string(head), params, value)
    }

    var description: String {
        let head = name + params.map { ";\($0.key)=\(ICS.quote($0.value))" }.joined()
        return ICS.fold("\(head):\(value)")
    }
}

/// A date or a time as Tasks reads it: an all-day date, or a time of day in the device's own zone
enum ICSTime: Equatable, Sendable {
    case date(year: Int, month: Int, day: Int)
    case local(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int)

    var isDate: Bool { if case .date = self { true } else { false } }

    /// As the JSON gives it: YYYY-MM-DD or YYYY-MM-DDTHH:MM
    var text: String {
        switch self {
        case let .date(y, m, d): String(format: "%04d-%02d-%02d", y, m, d)
        case let .local(y, m, d, h, mi, _): String(format: "%04d-%02d-%02dT%02d:%02d", y, m, d, h, mi)
        }
    }

    /// The moment, in the device's zone (midnight for a date)
    var date: Date? {
        var c = DateComponents()
        switch self {
        case let .date(y, m, d): (c.year, c.month, c.day) = (y, m, d)
        case let .local(y, m, d, h, mi, s): (c.year, c.month, c.day, c.hour, c.minute, c.second) = (y, m, d, h, mi, s)
        }
        return ICS.calendar(ICS.zone).date(from: c)
    }

    static func local(_ date: Date) -> ICSTime {
        let c = ICS.calendar(ICS.zone).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return .local(year: c.year!, month: c.month!, day: c.day!, hour: c.hour!, minute: c.minute!, second: c.second!)
    }
}

enum ICS {
    static let prodid = "-//Nightdrive//Tasks//EN"
    /// The zone local times are read and written in: the device's; the shared cases' runner sets UTC
    nonisolated(unsafe) static var zone = TimeZone.current

    static func string<S: Sequence>(_ scalars: S) -> String where S.Element == Unicode.Scalar {
        var v = String.UnicodeScalarView()
        v.append(contentsOf: scalars)
        return String(v)
    }

    static func partition(_ s: String, _ sep: Unicode.Scalar) -> (String, String) {
        let a = Array(s.unicodeScalars)
        guard let i = a.firstIndex(of: sep) else { return (s, "") }
        return (string(a[..<i]), string(a[(i + 1)...]))
    }

    /// Python's str.strip(chars) for one character
    static func strip(_ s: String, _ ch: Unicode.Scalar) -> String {
        var a = Array(s.unicodeScalars)
        while a.first == ch { a.removeFirst() }
        while a.last == ch { a.removeLast() }
        return string(a)
    }

    static func quote(_ v: String) -> String {
        v.unicodeScalars.contains { $0 == ";" || $0 == ":" || $0 == "," } ? "\"\(v)\"" : v
    }

    /// Lines past 75 octets go on with a space, cut between characters, not inside one
    static func fold(_ line: String) -> String {
        var out: [String] = [], cur = String.UnicodeScalarView(), octets = 0
        for ch in line.unicodeScalars {
            let n = String(ch).utf8.count
            if octets + n > (out.isEmpty ? ICSLine.fold : ICSLine.fold - 1) {
                out.append(String(cur))
                cur = String.UnicodeScalarView()
                octets = 0
            }
            cur.append(ch)
            octets += n
        }
        out.append(String(cur))
        return out.joined(separator: "\r\n ")
    }

    /// Lines end at CRLF or a bare LF only, as RFC 5545 has them; a line that goes on starts with a space or a tab
    static func unfold(_ text: String) -> [String] {
        let s = Array(text.unicodeScalars)
        var joined: [Unicode.Scalar] = []
        var i = 0
        while i < s.count {
            if s[i] == "\r", i + 2 < s.count, s[i + 1] == "\n", s[i + 2] == " " || s[i + 2] == "\t" { i += 3; continue }
            if s[i] == "\n", i + 1 < s.count, s[i + 1] == " " || s[i + 1] == "\t" { i += 2; continue }
            joined.append(s[i])
            i += 1
        }
        var out: [String] = [], cur: [Unicode.Scalar] = []
        i = 0
        while i < joined.count {
            if joined[i] == "\r", i + 1 < joined.count, joined[i + 1] == "\n" {
                out.append(string(cur)); cur = []; i += 2; continue
            }
            if joined[i] == "\n" { out.append(string(cur)); cur = []; i += 1; continue }
            cur.append(joined[i])
            i += 1
        }
        out.append(string(cur))
        return out
    }

    /// Every character a reader might end a line at becomes \n (ics.py's BREAKS), so a title can't start a property
    static let breaks: Set<Unicode.Scalar> = ["\n", "\r", "\u{0B}", "\u{0C}", "\u{1C}", "\u{1D}", "\u{1E}", "\u{85}",
                                              "\u{2028}", "\u{2029}"]

    static func escape(_ text: String) -> String {
        let s = Array(text.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        while i < s.count {
            let ch = s[i]
            if ch == "\r", i + 1 < s.count, s[i + 1] == "\n" {
                out.append(contentsOf: "\\n".unicodeScalars); i += 2; continue
            }
            switch ch {
            case "\\": out.append(contentsOf: "\\\\".unicodeScalars)
            case ";": out.append(contentsOf: "\\;".unicodeScalars)
            case ",": out.append(contentsOf: "\\,".unicodeScalars)
            default:
                if breaks.contains(ch) { out.append(contentsOf: "\\n".unicodeScalars) } else { out.append(ch) }
            }
            i += 1
        }
        return String(out)
    }

    static func unescape(_ value: String) -> String {
        let s = Array(value.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        while i < s.count {
            if s[i] == "\\", i + 1 < s.count, "\\;,nN".unicodeScalars.contains(s[i + 1]) {
                out.append(s[i + 1] == "n" || s[i + 1] == "N" ? "\n" : s[i + 1])
                i += 2
                continue
            }
            out.append(s[i])
            i += 1
        }
        return String(out)
    }

    static func calendar(_ zone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c
    }

    private static func digits(_ s: ArraySlice<Unicode.Scalar>) -> Int? {
        guard !s.isEmpty, s.allSatisfy({ $0.properties.numericType == .decimal && $0.isASCII }) else { return nil }
        return Int(string(s))
    }

    /// A DATE or DATE-TIME as an all-day date or a local time; nil if it can't be read. UTC (Z) and a TZID are moved
    /// into the device's zone; a zone it doesn't know is taken as local, as ics.py does.
    static func parseTime(_ line: ICSLine) -> ICSTime? {
        let v = Array(line.value.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars)
        func valid(_ y: Int, _ m: Int, _ d: Int) -> Bool {
            let c = calendar(TimeZone(identifier: "UTC")!)
            guard let date = c.date(from: DateComponents(year: y, month: m, day: d)) else { return false }
            let back = c.dateComponents([.year, .month, .day], from: date)
            return back.year == y && back.month == m && back.day == d
        }
        let dateOnly = v.count == 8 && digits(v[0..<8]) != nil
        if line.param("VALUE") == "DATE" || dateOnly {
            guard v.count >= 8, let y = digits(v[0..<4]), let m = digits(v[4..<6]), let d = digits(v[6..<8]),
                  valid(y, m, d) else { return nil }
            return .date(year: y, month: m, day: d)
        }
        guard v.count >= 15, v[8] == "T", let y = digits(v[0..<4]), let m = digits(v[4..<6]), let d = digits(v[6..<8]),
              let h = digits(v[9..<11]), let mi = digits(v[11..<13]), let s = digits(v[13..<15]),
              valid(y, m, d), h < 24, mi < 60, s < 62 else { return nil }
        let parts = DateComponents(year: y, month: m, day: d, hour: h, minute: mi, second: s)
        var zone: TimeZone?
        if v.last == "Z" { zone = TimeZone(identifier: "UTC") } else if let id = line.param("TZID") { zone = TimeZone(identifier: id) }
        if let zone, let moment = calendar(zone).date(from: parts) {
            return .local(moment)
        }
        return .local(year: y, month: m, day: d, hour: h, minute: mi, second: s)
    }

    /// A date as an all-day VALUE=DATE; a time as floating local time, which every client reads as the user's own
    static func timeLine(_ name: String, _ when: ICSTime) -> ICSLine {
        switch when {
        case let .date(y, m, d):
            ICSLine(name, [ICSParam(key: "VALUE", value: "DATE")], String(format: "%04d%02d%02d", y, m, d))
        case let .local(y, m, d, h, mi, s):
            ICSLine(name, [], String(format: "%04d%02d%02dT%02d%02d%02d", y, m, d, h, mi, s))
        }
    }

    static func stamp(_ now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f.string(from: now)
    }

    static func isDigits(_ s: String) -> Bool {
        !s.isEmpty && s.unicodeScalars.allSatisfy { $0.isASCII && $0.properties.numericType == .decimal }
    }
}

/// The file's lines, with the VTODO's own (not those of a VALARM inside it) reachable by name
struct VTodo: Sendable {
    var lines: [ICSLine]
    let start: Int

    init?(_ text: String) {
        lines = ICS.unfold(text).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map(ICSLine.parse)
        guard let i = lines.firstIndex(where: { $0.name == "BEGIN" && $0.value.uppercased() == "VTODO" }) else { return nil }
        start = i
    }

    init?(data: Data) {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        self.init(text)
    }

    static func new(_ summary: String, uid: String = UUID().uuidString.lowercased()) -> VTodo {
        let now = ICS.stamp()
        var t = VTodo(["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:\(ICS.prodid)", "BEGIN:VTODO", "UID:\(uid)",
                       "DTSTAMP:\(now)", "CREATED:\(now)", "STATUS:NEEDS-ACTION", "END:VTODO", "END:VCALENDAR"]
            .joined(separator: "\r\n"))!
        t.set("SUMMARY", summary)
        return t
    }

    /// Indexes of the VTODO's lines, without its nested components (VALARM)
    func own() -> [Int] {
        var out: [Int] = [], depth = 0
        var i = start + 1
        while i < lines.count {
            let l = lines[i]
            if l.name == "END" && depth == 0 { break }
            if l.name == "BEGIN" { depth += 1 } else if l.name == "END" { depth -= 1 } else if depth == 0 { out.append(i) }
            i += 1
        }
        return out
    }

    func line(_ name: String) -> ICSLine? {
        own().lazy.map { lines[$0] }.first { $0.name == name }
    }

    func get(_ name: String, _ fallback: String = "") -> String {
        line(name).map { ICS.unescape($0.value) } ?? fallback
    }

    func time(_ name: String) -> ICSTime? {
        line(name).flatMap(ICS.parseTime)
    }

    mutating func remove(_ name: String) {
        let own = Set(own())
        lines = lines.enumerated().filter { !($0.element.name == name && own.contains($0.offset)) }.map(\.element)
    }

    /// Replaces the property, or adds it before the VTODO's nested parts and its END
    mutating func put(_ line: ICSLine) {
        let own = own()
        if let i = own.first(where: { lines[$0].name == line.name }) {
            lines[i] = line
            return
        }
        lines.insert(line, at: (own.max() ?? start) + 1)
    }

    mutating func set(_ name: String, _ text: String) {
        if text.isEmpty { remove(name) } else { put(ICSLine(name, [], ICS.escape(text))) }
    }

    mutating func setTime(_ name: String, _ when: ICSTime?) {
        if let when { put(ICS.timeLine(name, when)) } else { remove(name) }
    }

    /// What a sync and other clients look at to see that it changed
    mutating func touch(_ now: Date = Date()) {
        put(ICSLine("DTSTAMP", [], ICS.stamp(now)))
        put(ICSLine("LAST-MODIFIED", [], ICS.stamp(now)))
        let seq = get("SEQUENCE", "0")
        put(ICSLine("SEQUENCE", [], String(ICS.isDigits(seq) ? (Int(seq) ?? 0) + 1 : 1)))
    }

    var text: String {
        lines.map(\.description).joined(separator: "\r\n") + "\r\n"
    }

    var data: Data { Data(text.utf8) }
}
