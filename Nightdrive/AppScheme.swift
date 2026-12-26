import Foundation
import WebKit

/// The page's own address in the app, `nightdrive://<computer>/` (Nightdrive #4071, protocol.md › The app's copy):
/// - its files come from the app's copy (WebCopy), with the computer's own headers (its Content-Security-Policy); the
///   page's own Reload waits for the copy to catch up with the computer first (ComputerLink.fresh, bridge 4), but not
///   its first load: the app opens on the copy at once and looks at the computer meanwhile (CompanionView), and new
///   files found then are the page's offer to reload (#4392);
/// - `/api/…` goes on to the computer (WebAPI says what may), through ProxyLoad; while the computer is off, it gets
///   `503 {"error": "<computer> isn't on"}` at once;
/// - `/api/tasks` and `/api/tasks/add|edit|attach`, the Tasks view's, are the app's own once a Hub is set (TasksAPI), with
///   `/api/tasks/undo` of an edit made here (#6034), and so
///   are the Notes view's `/api/notes…` (NotesAPI) and the Inbox view's `/api/inbox…` but a button's press and
///   `?as=m4a` (InboxAPI);
/// - `/api/recorder…`, the Recorder view's, is the app's own, Hub or not (RecorderAPI, #5511);
/// - `/api/podcasts…`, the Podcasts view's, is the app's own, Hub or not (PodcastsAPI, #5741);
/// - `/api/ask…`, Ask Claude's, goes to the Hub's Ask Claude instead while the computer is off and a Hub is set
///   (HubAskAPI, #4422);
/// - `GET /app/info` is the app's own answer: `{ web, host, seen }`, the copy's version (the page compares it with the
///   state's `web` to offer a reload), the computer's name and when it last answered (epoch ms, or null);
/// - `GET /app/snapshot/<host>` is the app's own too: that computer's sessions as it last wrote them to the Hub
///   (SnapshotRule), from the app's copy, for the page to show read only while the computer is off; 404 when none;
/// - `GET /app/calendar/<host>` the same for its calendar's copy, today's and tomorrow's events (#4285), for the
///   home's Today tile.
@MainActor
final class AppScheme: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = Machine.appScheme

    let link: ComputerLink
    /// The loads under way, by their task: a stopped one is answered no more (WebKit raises on it)
    private var live: [ObjectIdentifier: WKURLSchemeTask] = [:]
    private var proxies: [ObjectIdentifier: ProxyLoad] = [:]
    /// The page's first load is still to come: served from the copy as it is, without waiting for the computer
    private var first = true
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 7 * 24 * 3600     // the event stream stays open as long as the page
        // The demo's computer is answered in the app (DemoProtocol, #4996): a session of its own lists it itself
        config.protocolClasses = [DemoProtocol.self] + (config.protocolClasses ?? [])
        // Callbacks on the main queue: ProxyLoad answers the page's task there
        return URLSession(configuration: config, delegate: nil, delegateQueue: .main)
    }()

    init(link: ComputerLink) {
        self.link = link
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        live[id] = task
        guard let url = task.request.url,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return answer(task, 400, json: ["error": "Not an address"])
        }
        let path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        let method = task.request.httpMethod ?? "GET"
        // The demo's computer is all made up (DemoProtocol, #4996): the Hub's copies are the user's own, never its
        let hub = !DemoSnapshot.isDemo(link.machine)
        // An undo is the app's or the computer's by its body, read once: WebKit may hand it as a stream (#6034)
        let undo = method == "POST" && path == TasksAPI.undo ? Self.body(of: task.request) : nil
        if hub, TasksAPI.handles(method: method, path: path, body: undo) {
            // The Tasks view: from the app's own copy, synced through the Hub (TasksAPI), the computer on or off
            let body = undo ?? Self.body(of: task.request)
            Task {
                let (status, json) = await TasksAPI.answer(method: method, path: path, query: parts.percentEncodedQuery,
                                                           body: body)
                self.answer(task, status, json: json)
            }
        } else if hub, NotesAPI.handles(method: method, path: path) {
            // The Notes view: from the app's own copy of ~/Notes, synced through the Hub (NotesAPI)
            let body = Self.body(of: task.request)
            Task {
                let (status, data, type) = await NotesAPI.answer(method: method, path: path,
                                                                 query: parts.percentEncodedQuery, body: body)
                self.answer(task, status, body: data, type: type)
            }
        } else if hub, InboxAPI.handles(method: method, path: path, query: parts.percentEncodedQuery) {
            // The Inbox view: from the app's own copy of the inbox (InboxAPI); a button and ?as=m4a go on below
            let range = task.request.value(forHTTPHeaderField: "Range")
            Task {
                let a = await InboxAPI.answer(method: method, path: path, query: parts.percentEncodedQuery, range: range)
                self.answer(task, a.status, body: a.body, type: a.type, headers: a.headers)
            }
        } else if hub, RecorderAPI.handles(method: method, path: path) {
            // The Recorder view: the recordings made here and the transcripts that came back (RecorderAPI, #5511),
            // with or without a Hub; with none, they go to this computer (RecorderSender)
            RecorderSender.shared.computer = link.machine
            let range = task.request.value(forHTTPHeaderField: "Range")
            Task {
                let a = await RecorderAPI.answer(method: method, path: path, range: range)
                self.answer(task, a.status, body: a.body, type: a.type, headers: a.headers)
            }
        } else if hub, PodcastsAPI.handles(path: path) {
            // The Podcasts view: the app's own library, which it plays itself (PodcastsAPI, #5741)
            let body = Self.body(of: task.request)
            Task {
                let a = await PodcastsAPI.answer(method: method, path: path, query: parts.percentEncodedQuery, body: body)
                self.answer(task, a.status, body: a.body, type: a.type, headers: a.headers)
            }
        } else if path.hasPrefix("/api/") {
            guard WebAPI.allows(method: method, path: path) else {
                return answer(task, 403, json: ["error": "Not one of Companion's requests"])
            }
            Task { await self.forward(task, path: path, query: parts.percentEncodedQuery, body: undo) }
        } else if path == "/app/info" {
            Task { await self.info(task) }
        } else if method == "GET", path.hasPrefix(Self.snapshotPrefix) {
            copy(task, SnapshotRule.file, "snapshot",
                 host: String(path.dropFirst(Self.snapshotPrefix.count)).removingPercentEncoding ?? "")
        } else if method == "GET", path.hasPrefix(Self.calendarPrefix) {
            copy(task, SnapshotRule.calendar, "calendar copy",
                 host: String(path.dropFirst(Self.calendarPrefix.count)).removingPercentEncoding ?? "")
        } else {
            #if DEBUG
            if path == "/" { DebugStartProbe.mark("asked") }
            #endif
            let name = path == "/" ? nil : String(path.dropFirst()).removingPercentEncoding
            Task { await self.serve(task, name: name) }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        live[id] = nil
        proxies.removeValue(forKey: id)?.cancel()
    }

    // MARK: The copy

    private func serve(_ task: any WKURLSchemeTask, name: String?) async {
        // The page itself. Its own Reload: the copy brought up to the computer's first (#4214). Its first load: the copy
        // as it is, at once (#4392). It waited for the computer here too, which was the start's blank screen: ~0.3 s
        // with the computer on, up to the look's 6 s timeout when it was out of reach (on a tailnet, gone)
        let index = await link.copy.manifest?.index
        if name == nil || name == index {
            if first { first = false } else { await link.fresh() }
        }
        let manifest = await link.copy.manifest
        guard let manifest, let file = await link.copy.file(name ?? manifest.index) else {
            return answer(task, 404, json: ["error": "Not found"])
        }
        #if DEBUG
        if name == nil || name == index { DebugStartProbe.mark("index") }
        #endif
        answer(task, 200, body: file.data, type: file.type)
    }

    private func info(_ task: any WKURLSchemeTask) async {
        let web = await link.copy.manifest?.version
        let seen = link.seen.map { Int($0.timeIntervalSince1970 * 1000) }
        answer(task, 200, json: ["web": web as Any, "host": link.name, "seen": seen as Any])
    }

    // MARK: The snapshot and the calendar's copy

    private static let snapshotPrefix = "/app/snapshot/"
    private static let calendarPrefix = "/app/calendar/"

    private func copy(_ task: any WKURLSchemeTask, _ file: String, _ what: String, host: String) {
        guard let data = SnapshotRule.copy(in: HubService.shared.engine.folder, host: host, file: file) else {
            return answer(task, 404, json: ["error": "No \(what) of \(host)"])
        }
        answer(task, 200, body: data, type: "application/json")
    }

    // MARK: The computer

    /// body: the request's when it was read already
    private func forward(_ task: any WKURLSchemeTask, path: String, query: String?, body: Data?) async {
        await link.ready()
        let id = ObjectIdentifier(task)
        guard live[id] != nil else { return }
        if case .off = link.state {
            link.recheckIfDue()
            // Ask Claude while the computer is off: the Hub's (HubAskAPI, #4422)
            if HubAskAPI.handles(path: path), !DemoSnapshot.isDemo(link.machine) {
                return await hubAsk(task, path: path, query: query)
            }
            return answer(task, 503, json: ["error": "\(link.name) isn't on"])
        }
        var target = URLComponents(url: link.machine, resolvingAgainstBaseURL: false)!
        target.percentEncodedPath = path
        target.percentEncodedQuery = query
        guard let url = target.url else { return answer(task, 400, json: ["error": "Not an address"]) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: WebAPI.isStream(path) ? 30 : 15)
        request.httpMethod = task.request.httpMethod ?? "GET"
        for name in WebAPI.requestHeaders {
            if let value = task.request.value(forHTTPHeaderField: name) { request.setValue(value, forHTTPHeaderField: name) }
        }
        request.httpBody = body ?? Self.body(of: task.request)
        let fields = await headers()
        // Checked again after the last wait, with no other before the load is kept: a task WebKit stopped meanwhile
        // is answered no more (it raises on one), and its stop has already looked for the load to cancel (#4780)
        guard live[id] != nil else { return }
        let load = ProxyLoad(task: task, link: link, headers: fields) { [weak self] in
            self?.live[id] = nil
            self?.proxies[id] = nil
        }
        proxies[id] = load
        load.start(request, in: session)
    }

    private func hubAsk(_ task: any WKURLSchemeTask, path: String, query: String?) async {
        var headers: [String: String] = [:]
        for name in WebAPI.requestHeaders {
            if let value = task.request.value(forHTTPHeaderField: name) { headers[name] = value }
        }
        let (status, data, type) = await HubAskAPI.answer(method: task.request.httpMethod ?? "GET", path: path,
                                                          query: query, body: Self.body(of: task.request),
                                                          headers: headers)
        answer(task, status, body: data, type: type)
    }

    /// The page's body: WebKit hands a fetch's either as data or as a stream
    private static func body(of request: URLRequest) -> Data? {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }

    // MARK: Answers

    /// The computer's headers for every file and answer: its Content-Security-Policy and the rest (webfiles.py)
    private func headers() async -> [String: String] {
        await link.copy.manifest?.headers ?? [:]
    }

    private func answer(_ task: any WKURLSchemeTask, _ status: Int, json: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: json)) ?? Data("{}".utf8)
        answer(task, status, body: data, type: "application/json")
    }

    private func answer(_ task: any WKURLSchemeTask, _ status: Int, body: Data, type: String,
                        headers extra: [String: String] = [:]) {
        let id = ObjectIdentifier(task)
        Task {
            var fields = await headers()
            // Checked after the wait, on the main actor: a task stopped meanwhile is answered no more
            guard live.removeValue(forKey: id) != nil, let url = task.request.url else { return }
            fields["Content-Type"] = type
            fields["Content-Length"] = String(body.count)
            fields["Cache-Control"] = "no-cache"
            fields.merge(extra) { _, new in new }      // a file's range (InboxAPI)
            guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                 headerFields: fields) else { return }
            task.didReceive(response)
            task.didReceive(body)
            task.didFinish()
        }
    }
}
