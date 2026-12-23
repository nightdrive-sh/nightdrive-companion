import Foundation

/// The demo's computer (Nightdrive #4996): every request to its address (DemoSnapshot.host) is answered here, from the
/// snapshot in the app (Demo/companion-demo.json), so the rest of the app takes it as any computer: the page's copy
/// syncs from it (WebCopy), its requests go there (AppScheme, ProxyLoad), it answers (ComputerLink, Reachability), and
/// it has no push (its `/api/push` is 404). Registered for URLSession.shared at the start, and given to the sessions
/// of their own that ask the computer: AppScheme's and WebCopy's (#5770). RecorderSender's and HubAskAPI's never get the
/// demo's address (AppScheme keeps it from both). "Try the demo" on the computers' screen (PlacesView) adds it; it goes as any
/// computer does (swipe to delete).
final class DemoProtocol: URLProtocol {
    static let snapshot: DemoSnapshot? = {
        guard let url = Bundle.main.url(forResource: "companion-demo", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? DemoSnapshot(data: data)
    }()

    /// The server pings a quiet stream every 15 s; the page opens it again when it hears nothing for 40 (web/api.js)
    private static let pingEvery: TimeInterval = 15
    private var pings: Timer?

    override class func canInit(with request: URLRequest) -> Bool {
        DemoSnapshot.isDemo(request.url)
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url, let snapshot = Self.snapshot else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let path = (parts?.percentEncodedPath).flatMap { $0.isEmpty ? nil : $0 } ?? "/"
        let method = request.httpMethod ?? "GET"
        if method == "GET", path == "/api/events" {
            // The state once, then pings, and never finished: the page's stream, as the computer's
            respond(url, 200, ["Content-Type": "text/event-stream", "Cache-Control": "no-cache"])
            client?.urlProtocol(self, didLoad: snapshot.stateEvent(now: Date()))
            // On this loading thread's run loop, as URLProtocol's client wants, in every mode it may run in (a selector:
            // no closure to send across threads)
            let timer = Timer(timeInterval: Self.pingEvery, target: self, selector: #selector(ping), userInfo: nil,
                              repeats: true)
            RunLoop.current.add(timer, forMode: .common)
            pings = timer
            return
        }
        let a = snapshot.answer(method: method, path: path, query: parts?.percentEncodedQuery, now: Date())
        var headers = a.headers
        headers["Content-Length"] = String(a.body.count)
        headers["Cache-Control"] = "no-cache"
        respond(url, a.status, headers)
        if method != "HEAD" { client?.urlProtocol(self, didLoad: a.body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        pings?.invalidate()     // on the same thread it was added on: URLProtocol calls both there
        pings = nil
    }

    @objc private func ping() {
        client?.urlProtocol(self, didLoad: DemoSnapshot.ping)
    }

    private func respond(_ url: URL, _ status: Int, _ headers: [String: String]) {
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                             headerFields: headers) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }
}
