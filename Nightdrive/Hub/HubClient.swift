import Foundation

/// A file's state on the Hub as a read or a 409 gives it: version 0 means the Hub has no such file
struct HubFileState: Sendable, Equatable {
    var version: Int
    var hash: String?
    var deleted = false
    var body = Data()
    /// A 409's version whose content the Hub has lost (Hub-Damaged): no body, nothing to merge with
    var damaged = false

    /// Itself, once its content is what its hash says (a read, a write's 409), as Nightdrive's State.verified: the
    /// sync writes this body into the app's folder and agrees on its hash (#5622)
    func verified() throws -> HubFileState {
        if !(deleted || version == 0 || damaged), hash == nil || HubFolder.hash(body) != hash {
            throw HubProblem.protocolError("The Hub's content doesn't match its hash")
        }
        return self
    }
}

/// One entry of a changes answer: a path's state now (protocol.md › Changes)
struct HubChange: Decodable, Sendable, Equatable {
    let path: String
    let version: Int
    let hash: String?
    let size: Int
    let deleted: Bool
}

struct HubChangesPage: Decodable, Sendable {
    let changes: [HubChange]
    let cursor: Int
    let more: Bool?
}

struct HubWritten: Decodable, Sendable {
    let version: Int
    let hash: String?
    let changed: Bool?
}

/// What can go wrong talking to the Hub, in the kinds the sync treats apart (as Nightdrive's config/hub/lib/client.py):
/// - offline: can't reach it now (no network, Tailscale off, the Hub stopped behind tailscale serve). Normal for a
///   phone: the changes wait in the copy.
/// - serverChanged: another Hub answers at the address than the one this sync began with.
/// - conflict: a 409, with the Hub's state of the file.
/// - hub: the Hub answered with one of its errors (`bad_name`, `path_clash`…).
enum HubProblem: Error, Equatable {
    case offline(String)
    case serverChanged(String)
    case conflict(HubFileState)
    case hub(status: Int, code: String, message: String)

    /// An answer no Hub of the protocol gives (Nightdrive's client.protocol_error): the sync stops as an error, nothing
    /// of it written or agreed
    static func protocolError(_ message: String) -> HubProblem { .hub(status: 200, code: "protocol", message: message) }
}

/// The state a read gave of a listed change (not deleted since), as Nightdrive's client.checked_listed: its version
/// can't be older than the list's, and the same version has the same content. A read with another hash at the listed
/// version would be agreed as that version and its content pushed back as this device's edit (#5622). A newer version
/// is a write since the list was made, its body checked against its own hash (verified).
func checkedListed(_ change: HubChange, _ state: HubFileState) throws -> HubFileState {
    if state.version < change.version || (state.version == change.version && state.hash != change.hash) {
        throw HubProblem.protocolError("The Hub's \(change.path) isn't the version or content it listed")
    }
    return state
}

/// The Hub's requests (the Hub repo's docs/protocol.md). One URLSession without caches or cookies: every answer must
/// come from the Hub, never a cached GET.
struct HubClient: Sendable {
    static let protocolVersion = 1
    /// A request's own timeout (URLRequest's: the longest wait for the next bytes), unless the client was given another
    static let timeout: TimeInterval = 30
    /// The most an answer read into memory may be: a whole write's limit (protocol.md › Write a file), far more than
    /// any JSON answer. A hostile or broken Hub's longer one (a Content-Length of gigabytes, a body without end) is
    /// refused, not read until memory runs out (Nightdrive's client.MAX_BODY, #5622)
    static let maxBody = 64 << 20
    /// A proxy's answers while the Hub behind it is down: tailscale serve answers 502 while the Hub is stopped
    static let gatewayDown: Set<Int> = [502, 503, 504]

    let base: URL
    /// The id every answer must carry; nil until info() has told it
    var server: String?
    /// The most the Hub takes in one piece of an upload (Info's `uploads.chunk`), nil for a Hub that takes whole
    /// writes only (protocol.md › Big files); set with server from info()
    var chunk: Int?
    let session: URLSession
    /// Each request's timeout: a Hub that stops answering mid-sync (a phone's VPN gone dark) ends the sync this long
    /// after, as out of reach. Shorter in the tests
    var timeout: TimeInterval
    /// maxBody, smaller in the tests
    var maxBody = HubClient.maxBody

    init(base: URL, server: String? = nil, session: URLSession = HubClient.makeSession(),
         timeout: TimeInterval = HubClient.timeout) {
        self.base = base
        self.server = server
        self.session = session
        self.timeout = timeout
    }

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.waitsForConnectivity = false     // offline is an answer, not a wait: the copy keeps the change
        // A backstop for an answer that trickles in and never ends, which the requests' own timeout (the longest
        // silence) doesn't catch: a file of the copy is at most a few MB (Nightdrive #4380)
        config.timeoutIntervalForResource = 300
        return URLSession(configuration: config)
    }

    // MARK: Plain requests

    /// (status, answer, body) of `target`, an already encoded path and query under the base (`/v1/info`).
    func request(_ method: String, _ target: String, body: Data? = nil, headers: [String: String] = [:],
                 timeout: TimeInterval? = nil) async throws -> (Int, HTTPURLResponse, Data) {
        var root = base.absoluteString
        while root.hasSuffix("/") { root.removeLast() }
        guard let url = URL(string: root + target) else { throw HubProblem.hub(status: 0, code: "bad_name", message: target) }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout ?? self.timeout)
        req.httpMethod = method
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let body {
            req.httpBody = body
            req.setValue(String(body.count), forHTTPHeaderField: "Content-Length")
        }
        let bytes: URLSession.AsyncBytes, response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: req)
        } catch {
            throw offline(error)
        }
        // A body left unread (a proxy's answer, a refused length) isn't waited for: done with, the task is ended
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw HubProblem.offline("Not an HTTP answer") }
        let answeredBy = http.value(forHTTPHeaderField: "Hub-Server")
        if Self.gatewayDown.contains(http.statusCode) && answeredBy == nil {
            // Every answer of a Hub's has Hub-Server, so this one is the proxy's: the Hub is down, not broken
            throw HubProblem.offline("The Hub at \(base.host ?? "?") isn't running (\(http.statusCode))")
        }
        if let server, let answeredBy, answeredBy != server {
            throw HubProblem.serverChanged("Another Hub answers at this address (\(answeredBy), not \(server))")
        }
        return (http.statusCode, http, try await read(bytes, http))
    }

    /// The answer's body, never more than maxBody: a Content-Length over it is refused unread, a body without one read
    /// only to the cap. One cut short of its Content-Length is URLSession's error, so offline (#5622)
    private func read(_ bytes: URLSession.AsyncBytes, _ http: HTTPURLResponse) async throws -> Data {
        var expected = 0
        if let length = http.value(forHTTPHeaderField: "Content-Length") {
            guard !length.isEmpty, length.utf8.allSatisfy({ (0x30...0x39).contains($0) }), let n = Int(length),
                  n <= maxBody else {
                throw HubProblem.protocolError("The Hub's answer is over \(maxBody >> 20) MiB (\(length.prefix(20)) bytes)")
            }
            expected = n
        }
        var data = Data()
        data.reserveCapacity(expected)
        var chunk = [UInt8]()
        chunk.reserveCapacity(1 << 16)
        do {
            for try await byte in bytes {
                chunk.append(byte)
                if chunk.count == 1 << 16 || data.count + chunk.count > maxBody {
                    data.append(contentsOf: chunk)
                    chunk.removeAll(keepingCapacity: true)
                    if data.count > maxBody { break }
                }
            }
        } catch {
            throw offline(error)
        }
        data.append(contentsOf: chunk)
        if data.count > maxBody {
            throw HubProblem.protocolError("The Hub's answer is over \(maxBody >> 20) MiB")
        }
        return data
    }

    private func offline(_ error: Error) -> Error {
        if error is CancellationError { return CancellationError() }
        if let e = error as? URLError, e.code == .cancelled { return CancellationError() }
        return HubProblem.offline("Can't reach the Hub at \(base.host ?? "?"): \(error.localizedDescription)")
    }

    private func json<T: Decodable>(_ type: T.Type, _ method: String, _ target: String,
                                    timeout: TimeInterval? = nil) async throws -> T {
        let (status, _, data) = try await request(method, target, timeout: timeout)
        guard status == 200 else { throw Self.error(status, data) }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw HubProblem.hub(status: status, code: "?", message: "Not a Hub's answer")
        }
    }

    static func error(_ status: Int, _ data: Data) -> HubProblem {
        let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return .hub(status: status, code: d?["error"] as? String ?? "?",
                    message: d?["message"] as? String ?? "Not a Hub's answer")
    }

    static func state(_ http: HTTPURLResponse, _ body: Data) -> HubFileState {
        HubFileState(version: Int(http.value(forHTTPHeaderField: "Hub-Version") ?? "") ?? 0,
                     hash: http.value(forHTTPHeaderField: "Hub-Hash"),
                     deleted: http.value(forHTTPHeaderField: "Hub-Deleted") == "1", body: body,
                     damaged: http.value(forHTTPHeaderField: "Hub-Damaged") == "1")
    }

    /// Segment by segment, every character but the unreserved ones escaped (protocol.md › Requests)
    static func encode(_ segment: some StringProtocol) -> String {
        String(segment).addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
    private static let unreserved = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    static func fileTarget(_ collection: String, _ path: String) -> String {
        "/v1/c/\(encode(collection))/files/" + path.split(separator: "/", omittingEmptySubsequences: false)
            .map { encode($0) }.joined(separator: "/")
    }

    // MARK: The protocol's requests

    struct Info: Decodable, Sendable {
        let name: String?
        let `protocol`: Int?
        let server: String?
        let uploads: Uploads?
        struct Uploads: Decodable, Sendable { let chunk: Int? }
    }

    func info() async throws -> Info {
        let d = try await json(Info.self, "GET", "/v1/info")
        guard d.protocol == Self.protocolVersion, d.server?.isEmpty == false else {
            throw HubProblem.hub(status: 200, code: "protocol", message: "Not a Nightdrive Hub of protocol 1")
        }
        return d
    }

    /// A collection as /v1/collections tells it: its newest version and how many live files it has
    struct Collection: Decodable, Sendable {
        let name: String
        let version: Int
        let files: Int?
    }

    /// [collection: its newest version] of the collections the Hub has
    func collections() async throws -> [String: Int] {
        Dictionary(try await collectionList().map { ($0.name, $0.version) }, uniquingKeysWith: max)
    }

    func collectionList() async throws -> [Collection] {
        struct Answer: Decodable { let collections: [Collection] }
        return try await json(Answer.self, "GET", "/v1/collections").collections
    }

    /// One page of changes after `since`. With `wait`, the Hub holds the request until there are some or the time is
    /// up (protocol.md › Changes); the request's own timeout is a little longer.
    func changes(_ collection: String, since: Int, wait: Int = 0) async throws -> HubChangesPage {
        var target = "/v1/c/\(Self.encode(collection))/changes?since=\(since)"
        if wait > 0 { target += "&wait=\(wait)" }
        return try await json(HubChangesPage.self, "GET", target, timeout: TimeInterval(wait) + min(15, timeout))
    }

    /// A file's state with its content; version 0 when the Hub never had it
    func get(_ collection: String, _ path: String) async throws -> HubFileState {
        let (status, http, data) = try await request("GET", Self.fileTarget(collection, path))
        switch status {
        case 200, 410: return try Self.state(http, data).verified()
        case 404: return HubFileState(version: 0)
        default: throw Self.error(status, data)
        }
    }

    /// Writes `body` on top of version `base`; .conflict with the Hub's state on 409
    func put(_ collection: String, _ path: String, _ body: Data, base: Int, hash: String) async throws -> HubWritten {
        let (status, http, data) = try await request(
            "PUT", Self.fileTarget(collection, path) + "?base=\(base)", body: body,
            headers: ["Hub-Hash": hash, "Content-Type": "application/octet-stream"])
        if status == 409 { throw HubProblem.conflict(try Self.state(http, data).verified()) }
        guard status == 200 else { throw Self.error(status, data) }
        guard let w = try? JSONDecoder().decode(HubWritten.self, from: data) else {
            throw HubProblem.hub(status: status, code: "?", message: "Not a Hub's answer")
        }
        return w
    }

    /// Deletes on top of version `base`; .conflict on 409; nil when the Hub has no such file (404)
    func delete(_ collection: String, _ path: String, base: Int) async throws -> HubWritten? {
        let (status, http, data) = try await request("DELETE", Self.fileTarget(collection, path) + "?base=\(base)")
        if status == 409 { throw HubProblem.conflict(try Self.state(http, data).verified()) }
        if status == 404 { return nil }
        guard status == 200 else { throw Self.error(status, data) }
        return try? JSONDecoder().decode(HubWritten.self, from: data)
    }
}
