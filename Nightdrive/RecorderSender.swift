import Foundation

/// The recordings made here going straight to the computer when there is no Hub (Nightdrive #5511, protocol.md ›
/// Recorder): each one the computer hasn't had is posted to its `POST /api/recorder/upload`, which Recorder takes in,
/// and a transcript the computer has made since is fetched from `GET /api/recorder/NAME` and kept beside the recording
/// (RecorderCopy). A post that can't reach the computer stops the round: the next one (the page's next look at the
/// list, a recording saved) tries again. With a Hub set nothing goes this way: the Hub carries them, so a recording
/// never reaches a computer twice.
@MainActor
final class RecorderSender {
    static let shared = RecorderSender()

    /// The computer the page is on (AppScheme sets it); nil for the demo's, which takes nothing
    var computer: URL?
    private var running: Task<Void, Never>?
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 15 * 60       // an hour's recording on a slow uplink
        return URLSession(configuration: config)
    }()

    func kick() {
        guard running == nil, !RecorderAPI.hub, let computer else { return }
        let copy = RecorderAPI.copy
        running = Task {
            defer { running = nil }
            for name in copy.undelivered() {
                guard await send(name, to: computer, copy: copy) else { return }
            }
            for name in copy.awaitingText() {
                guard let text = await fetchText(name, from: computer) else { continue }
                copy.keepText(name, text)
            }
        }
    }

    private func url(_ computer: URL, _ path: String, _ query: [URLQueryItem] = []) -> URL? {
        var c = URLComponents(url: computer, resolvingAgainstBaseURL: false)
        c?.percentEncodedPath = path
        c?.queryItems = query.isEmpty ? nil : query
        return c?.url
    }

    /// true when the computer answered (taken in, or refused for good: then it is marked so it isn't sent again)
    private func send(_ name: String, to computer: URL, copy: RecorderCopy) async -> Bool {
        guard let file = copy.audio(name),
              let target = url(computer, "/api/recorder/upload", [URLQueryItem(name: "device", value: copy.deviceID),
                                                                  URLQueryItem(name: "name", value: name)]) else { return true }
        var request = URLRequest(url: target)
        request.httpMethod = "POST"
        request.setValue("1", forHTTPHeaderField: "X-Companion")
        request.setValue("audio/mp4", forHTTPHeaderField: "Content-Type")
        do {
            let (_, response) = try await session.upload(for: request, fromFile: file,
                                                                delegate: SameOriginRedirects.shared)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { copy.delivered(name) }
            // 404: a computer without Recorder; 5xx: try again later. A 400 (a name it won't take) would come back
            // every time: it stays waiting, and the page shows it so
            return status != 0 && status < 500
        } catch {
            return false
        }
    }

    private func fetchText(_ name: String, from computer: URL) async -> String? {
        let enc = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name
        guard let target = url(computer, "/api/recorder/\(enc)") else { return nil }
        guard let (data, response) = try? await session.data(from: target, delegate: SameOriginRedirects.shared),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["transcript"] as? String
    }
}
