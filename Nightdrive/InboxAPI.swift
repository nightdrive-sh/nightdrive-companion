import Foundation

/// The page's Inbox view in the app (Nightdrive #4246, Companion's protocol.md › Inbox): `GET /api/inbox`,
/// `/api/inbox/ID`, `/api/inbox/ID/files/NAME` and `POST /api/inbox/ID/read|unread|archive|unarchive` are answered
/// here, from the app's own copy of the inbox (InboxCopy), never by the computer: a message opens with the computer
/// off, and a mark made with no network waits in the copy until the Hub answers. A button (`POST …/press`) is the
/// computer's alone, and so is `?as=m4a` (ffmpeg on the computer converts the audio): both go on to it (AppScheme),
/// 503 while it is off. With no Hub set everything goes on to the computer as before.
@MainActor
enum InboxAPI {
    static let copy = InboxCopy(root: HubService.shared.engine.folder.files(InboxRule.collection))

    struct Answer {
        var status: Int
        var body: Data
        var type = "application/json"
        var headers: [String: String] = [:]
    }

    /// The request's path after /api/inbox, decoded: [] the list, [ID] a message, [ID, "files", NAME], [ID, MARK]
    private static func parts(_ path: String) -> [String]? {
        guard path == "/api/inbox" || path.hasPrefix("/api/inbox/") else { return nil }
        return path.dropFirst("/api/inbox".count).split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
    }

    /// The query's fields, a + as a space as the form encoding has it: the page's URLSearchParams writes ?q=a+b
    private static func items(_ query: String?) -> [URLQueryItem] {
        query.flatMap { URLComponents(string: "?" + $0.replacingOccurrences(of: "+", with: "%20"))?.queryItems } ?? []
    }

    static func handles(method: String, path: String, query: String?) -> Bool {
        guard HubService.shared.hubURL != nil, let p = parts(path) else { return false }
        switch (method, p.count) {
        case ("GET", 0), ("GET", 1): return true
        case ("GET", 3):
            return p[1] == "files" && !items(query).contains { $0.name == "as" && $0.value == "m4a" }
        case ("POST", 2): return InboxCopy.Mark(rawValue: p[1]) != nil
        default: return false
        }
    }

    static func answer(method: String, path: String, query: String?, range: String?) async -> Answer {
        let p = parts(path) ?? []
        let q = items(query)
        let copy = copy
        do {
            switch p.count {
            case 0:
                let listing = InboxCopy.Listing { name in q.first { $0.name == name }?.value }
                // Off the main actor: a first read reads every message of the copy
                var got = await Task.detached { InboxBox(copy.list(listing)) }.value.value
                if got["same"] == nil { got["sync"] = TasksAPI.sync("inbox") }
                return json(200, got)
            case 1:
                return json(200, try copy.show(p[0]))
            case 3:
                let (url, type) = try copy.file(p[0], p[2])
                return try file(url, type: type, range: range)
            default:
                let engine = HubService.shared.engine
                let write: InboxCopy.Write = { path, data in try await engine.write(InboxRule.collection, path, data) }
                return json(200, try await copy.mark(p[0], InboxCopy.Mark(rawValue: p[1])!, write: write))
            }
        } catch let e as InboxCopy.Problem {
            return json(e.status, ["error": e.message])
        } catch {
            return json(500, ["error": "Inbox didn't answer: \(error.localizedDescription)"])
        }
    }

    /// The file whole (200) or the range asked for (206); 416 past its end. iOS's <audio> and <video> play nothing
    /// without ranges. Mapped, not read: a video's first probe asks for two bytes. Recorder's sound too (RecorderAPI)
    static func file(_ url: URL, type: String, range: String?) throws -> Answer {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        let span: (Int, Int)?
        do {
            span = try InboxCopy.byteRange(range, size: data.count)
        } catch {
            return Answer(status: 416, body: Data(), type: type, headers: ["Content-Range": "bytes */\(data.count)"])
        }
        let (start, end) = span ?? (0, data.count - 1)
        var headers = ["Accept-Ranges": "bytes"]
        if span != nil { headers["Content-Range"] = "bytes \(start)-\(end)/\(data.count)" }
        let body = end < start ? Data() : Data(data[start...end])     // an empty file: nothing
        return Answer(status: span == nil ? 200 : 206, body: body, type: type, headers: headers)
    }

    private static func json(_ status: Int, _ value: [String: Any]) -> Answer {
        Answer(status: status, body: (try? JSONSerialization.data(withJSONObject: value)) ?? Data("{}".utf8))
    }
}

/// A JSON object handed from a read's task to the main actor, which alone uses it from then on
private struct InboxBox: @unchecked Sendable {
    let value: [String: Any]
    init(_ value: [String: Any]) { self.value = value }
}
