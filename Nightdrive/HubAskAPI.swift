import Foundation

/// Ask Claude on the Hub's machine while the computer is off (Nightdrive #4399's plan, step 2, #4422): the page's
/// `/api/ask…` requests, which go to the computer while it is on, go to the Hub's nightdrive-hub-ask (#4421) while it
/// is off. It speaks Companion's Ask Claude requests (protocol.md › Ask Claude) and `GET /api/ask/state`, whose
/// `"hub": true` tells the page the conversation is the Hub's (askdata.js): its tile isn't dimmed, its view says what
/// Claude can reach there. With no hub-ask (not installed, an old Nightdrive) the page gets its answer, 404 or 503, and
/// dims the tile as before.
///
/// hub-ask is on the Hub's machine under `tailscale serve --https=8471` (config/hub/ask/install.py), so its address is
/// the Hub's own with that port; tailscale serve sets the owner's login it checks. The answers are small JSON (no
/// stream: the page asks for the state again while a request runs), so they are fetched whole and handed on.
@MainActor
enum HubAskAPI {
    static let port = 8471
    static let timeout: TimeInterval = 15

    /// One of Ask Claude's requests, and a Hub to send it to
    static func handles(path: String) -> Bool {
        guard address != nil else { return false }
        return path == "/api/ask" || path.hasPrefix("/api/ask/")
    }

    /// hub-ask's address: the Hub's host on its port; a debug build's `-hubask.url` puts a test's in its place
    static var address: URL? {
        #if DEBUG
        if let s = UserDefaults.standard.string(forKey: "hubask.url"), let url = URL(string: s) { return url }
        #endif
        guard let hub = HubService.shared.hubURL,
              var parts = URLComponents(url: hub, resolvingAgainstBaseURL: false) else { return nil }
        parts.port = port
        parts.path = ""
        return parts.url
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = timeout
        return URLSession(configuration: config)
    }()

    /// (status, body, content type) of hub-ask's answer; 503 in Companion's words when it can't be reached
    static func answer(method: String, path: String, query: String?, body: Data?,
                       headers: [String: String]) async -> (Int, Data, String) {
        guard let base = address, var target = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return failure(503, "No Hub set")
        }
        target.percentEncodedPath = path
        target.percentEncodedQuery = query
        guard let url = target.url else { return failure(400, "Not an address") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if method == "POST" { request.httpBody = body ?? Data() }
        do {
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse
            return (http?.statusCode ?? 502, data, http?.value(forHTTPHeaderField: "Content-Type") ?? "application/json")
        } catch {
            return failure(503, "The Hub's Ask Claude isn't reachable")
        }
    }

    private static func failure(_ status: Int, _ words: String) -> (Int, Data, String) {
        let data = (try? JSONSerialization.data(withJSONObject: ["error": words])) ?? Data("{}".utf8)
        return (status, data, "application/json")
    }
}
