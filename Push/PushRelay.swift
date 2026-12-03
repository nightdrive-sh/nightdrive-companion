import Foundation

/// Which APNs host a device token belongs to: a build signed for development gets a sandbox token.
enum APNsEnvironment: String, Codable, Sendable {
    case production, sandbox
}

/// One address at the relay: where a computer sends this device's notifications, bound to that computer's VAPID key.
struct RelayAddress: Codable, Hashable, Sendable {
    let endpoint: URL
    /// Lets the app check and delete the address; the relay keeps only its hash.
    let secret: String

    /// The id APNs' payload carries as `a`
    var id: String { endpoint.lastPathComponent }

    /// Whether the address was made by the relay at `base`. One that wasn't is from a relay the app used before.
    func isAt(_ base: URL) -> Bool {
        endpoint.scheme == base.scheme && endpoint.host() == base.host() && endpoint.port == base.port
    }
}

enum PushError: Error, Equatable {
    /// No answer (offline, the host down)
    case unreachable
    /// An answer, and a no: the status and the body's words
    case refused(Int, String)
}

/// The push relay (Ferry's relay code, installed for Companion: Nightdrive #4359): it holds Apple's push key and passes
/// on what it can't read. Its API is Ferry's relay/README.md.
protocol PushRelay: Sendable {
    /// Where new addresses are made.
    var base: URL { get }
    func register(token: String, env: APNsEnvironment, vapid: String) async throws -> RelayAddress
    /// false once the relay has dropped the address (a dead token, a lost or replaced relay).
    func exists(_ address: RelayAddress) async throws -> Bool
    func delete(_ address: RelayAddress) async throws
}

struct HTTPRelay: PushRelay {
    static let timeout: TimeInterval = 8

    let base: URL
    private let session: URLSession

    init(base: URL, session: URLSession = .shared) {
        self.base = base
        self.session = session
    }

    func register(token: String, env: APNsEnvironment, vapid: String) async throws -> RelayAddress {
        var req = URLRequest(url: base.appending(path: "v1/register"), timeoutInterval: Self.timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["token": token, "env": env.rawValue, "vapid": vapid])
        let (data, _) = try await PushHTTP.load(req, session: session)
        return try JSONDecoder().decode(RelayAddress.self, from: data)
    }

    func exists(_ address: RelayAddress) async throws -> Bool {
        try await PushHTTP.load(request(address, method: "GET"), session: session, allowing: [404]).1 != 404
    }

    func delete(_ address: RelayAddress) async throws {
        _ = try await PushHTTP.load(request(address, method: "DELETE"), session: session, allowing: [404])
    }

    private func request(_ address: RelayAddress, method: String) -> URLRequest {
        var req = URLRequest(url: address.endpoint, timeoutInterval: Self.timeout)
        req.httpMethod = method
        req.setValue("Bearer \(address.secret)", forHTTPHeaderField: "Authorization")
        return req
    }
}

/// One request, its status checked: 4xx/5xx a PushError.refused unless allowed, no answer PushError.unreachable
enum PushHTTP {
    static func load(_ req: URLRequest, session: URLSession, allowing: Set<Int> = []) async throws -> (Data, Int) {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch let e as URLError where e.code == .cancelled {
            throw CancellationError()
        } catch {
            throw PushError.unreachable
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status >= 400, !allowing.contains(status) {
            throw PushError.refused(status, String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (data, status)
    }
}
