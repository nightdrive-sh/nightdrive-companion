import Foundation

/// Companion's demo, recorded (Nightdrive #4996): the computer the app shows with no Nightdrive of one's own, for
/// Apple's beta review and anyone trying the app first. The snapshot is Nightdrive's config/companion/lib/demosnap.py's,
/// made by tools/demo-snapshot.sh into Nightdrive/Demo/companion-demo.json: the page's files, the state its stream
/// sends, and each GET's answer. DemoProtocol answers the demo's address from it by the rules here, the same as
/// demosnap.answer()'s (keep both alike; DemoSnapshotTests and demosnap_test.py hold the same cases):
/// - a GET or HEAD: the answer kept for its path and its query percent-decoded, else for its path alone (a list's
///   `?since=` gets the whole list), else 404;
/// - anything else (a POST): 409 with `denied`, which the page shows as its toast: the demo shows, it does nothing;
/// - the times move with the day it is opened, so "today" is today: each date (a JSON text that is, or starts with,
///   YYYY-MM-DD) by the whole days since the recording, each epoch time (seconds or ms, 2020–2059, a JSON number) by
///   the time since it.
struct DemoSnapshot: Sendable {
    /// The demo's address: `.invalid` never resolves, so nothing of it can reach a network
    static let host = "demo.nightdrive.invalid"
    static let url = URL(string: "https://\(host):8443/")!
    static let denied = "This is the demo: with your own computer, this happens there."
    static let ping = Data("event: ping\ndata:\n\n".utf8)

    struct Answer: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    private struct Stored: Decodable, Sendable {
        let status: Int
        let headers: [String: String]
        let text: String?
        let b64: String?
    }

    private struct File: Decodable {
        let format: Int
        let recorded: Int64
        let today: String
        let state: String
        let answers: [String: Stored]
    }

    enum Problem: Error { case format(Int), today(String) }

    /// When it was recorded (epoch ms) and that day (YYYY-MM-DD, the recording computer's)
    let recorded: Int64
    let today: String
    let state: String
    private let answers: [String: Stored]

    init(data: Data) throws {
        let file = try JSONDecoder().decode(File.self, from: data)
        guard file.format == 1 else { throw Problem.format(file.format) }
        guard Self.day(file.today) != nil else { throw Problem.today(file.today) }
        recorded = file.recorded
        today = file.today
        state = file.state
        answers = file.answers
    }

    static func isDemo(_ url: URL?) -> Bool {
        url?.host?.lowercased() == host
    }

    /// What an answer is kept under: its path as sent, and its query percent-decoded
    static func key(path: String, query: String?) -> String {
        guard let query, !query.isEmpty else { return path }
        return path + "?" + (query.removingPercentEncoding ?? query)
    }

    /// path: percent-encoded, as the request has it; query: the same, without its "?"
    func answer(method: String, path: String, query: String?, now: Date) -> Answer {
        let json = ["Content-Type": "application/json"]
        guard method == "GET" || method == "HEAD" else {
            let body = (try? JSONSerialization.data(withJSONObject: ["error": Self.denied])) ?? Data()
            return Answer(status: 409, headers: json, body: body)
        }
        guard let a = answers[Self.key(path: path, query: query)] ?? answers[path] else {
            return Answer(status: 404, headers: json, body: Data(#"{"error": "Not in the demo"}"#.utf8))
        }
        let body: Data
        if let text = a.text {
            let isJSON = (a.headers["Content-Type"] ?? "").hasPrefix("application/json")
            body = Data((isJSON ? moved(text, now: now) : text).utf8)
        } else {
            body = a.b64.flatMap { Data(base64Encoded: $0) } ?? Data()
        }
        return Answer(status: a.status, headers: a.headers, body: body)
    }

    /// The event stream's first event: the state, its times moved
    func stateEvent(now: Date) -> Data {
        Data("event: state\ndata: \(moved(state, now: now))\n\n".utf8)
    }

    func moved(_ text: String, now: Date) -> String {
        let nowMs = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
        var local = Calendar(identifier: .gregorian)
        local.timeZone = .current
        let parts = local.dateComponents([.year, .month, .day], from: now)
        let days = Self.day(String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0))
            .flatMap { todayDate in Self.day(today).map { Self.utc.dateComponents([.day], from: $0, to: todayDate).day ?? 0 } }
        return Self.shift(text, days: days ?? 0, ms: nowMs - recorded)
    }

    // MARK: Moving the times

    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    // Made once and only read: NSRegularExpression is safe to share
    nonisolated(unsafe) private static let date = try! NSRegularExpression(pattern: #"(?<=")(20[2-5]\d)-(\d\d)-(\d\d)(?=[T"])"#)
    nonisolated(unsafe) private static let epoch = try! NSRegularExpression(
        pattern: #"(?<=[:\[,])(\s*)(1[6-9]\d{8}|2[0-8]\d{8})(\d{3})?(\.\d+)?(?=\s*[,\]}])"#)

    /// A day as midnight UTC, for counting whole days
    private static func day(_ text: String) -> Date? {
        let p = text.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return utc.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    /// A JSON text with its dates moved by `days` and its epoch times by `ms`
    static func shift(_ text: String, days: Int, ms: Int64) -> String {
        var out = text
        if days != 0 {
            out = replace(date, in: out) { g in
                guard let y = Int(g[1]), let m = Int(g[2]), let d = Int(g[3]),
                      let then = utc.date(from: DateComponents(year: y, month: m, day: d)),
                      let moved = utc.date(byAdding: .day, value: days, to: then) else { return g[0] }
                let c = utc.dateComponents([.year, .month, .day], from: moved)
                return String(format: "%04d-%02d-%02d", c.year ?? y, c.month ?? m, c.day ?? d)
            }
        }
        if ms != 0 {
            out = replace(epoch, in: out) { g in
                if !g[3].isEmpty, let n = Int64(g[2] + g[3]) {                  // ms
                    return g[1] + String(n + ms) + g[4]
                }
                guard let n = Int64(g[2]) else { return g[0] }
                let seconds = Int64((Double(ms) / 1000).rounded(.down))        // as Python's //
                return g[1] + String(n + seconds) + g[4]
            }
        }
        return out
    }

    /// Each match replaced by what `with` makes of its groups (g[0] the whole match, "" for a group that didn't take part)
    private static func replace(_ re: NSRegularExpression, in text: String, with: ([String]) -> String) -> String {
        let ns = text as NSString
        var out = ""
        var at = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: at, length: m.range.location - at))
            let groups = (0..<m.numberOfRanges).map { i in
                m.range(at: i).location == NSNotFound ? "" : ns.substring(with: m.range(at: i))
            }
            out += with(groups)
            at = m.range.location + m.range.length
        }
        return out + ns.substring(from: at)
    }
}
