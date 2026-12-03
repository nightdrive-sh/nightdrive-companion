import Foundation

/// A computer's side of the notifications (Nightdrive #2894's contract, Companion's server: #4361): its VAPID key, and
/// this device's subscription, kept there per device.
protocol PushComputer: Sendable {
    /// The computer's VAPID public key (base64url); nil when its Nightdrive sends no notifications (404).
    /// Throws PushError.unreachable when it doesn't answer.
    func vapid(_ machine: URL) async throws -> String?
    func subscribe(_ machine: URL, _ subscription: PushSubscription) async throws
    func unsubscribe(_ machine: URL, device: String) async throws
}

/// What the computer keeps for this device: where to send (the relay address) and the keys to encrypt with
struct PushSubscription: Codable, Equatable, Sendable {
    let endpoint: String
    let p256dh: String
    let auth: String
    /// A stable id of this install: the same device again replaces its subscription
    let device: String
    /// "iPhone", "iPad": for the computer's list
    let name: String
}

struct HTTPComputer: PushComputer {
    static let timeout: TimeInterval = 8

    private let session: URLSession

    init(session: URLSession = .shared) { self.session = session }

    func vapid(_ machine: URL) async throws -> String? {
        let req = URLRequest(url: machine.appending(path: "api/push"), cachePolicy: .reloadIgnoringLocalCacheData,
                             timeoutInterval: Self.timeout)
        let (data, status) = try await PushHTTP.load(req, session: session, allowing: [404])
        guard status != 404 else { return nil }
        struct Answer: Decodable { let vapid: String? }
        return try JSONDecoder().decode(Answer.self, from: data).vapid.flatMap { $0.isEmpty ? nil : $0 }
    }

    func subscribe(_ machine: URL, _ subscription: PushSubscription) async throws {
        _ = try await PushHTTP.load(request(machine, "POST", try JSONEncoder().encode(subscription)), session: session)
    }

    func unsubscribe(_ machine: URL, device: String) async throws {
        _ = try await PushHTTP.load(request(machine, "DELETE", try JSONEncoder().encode(["device": device])),
                                    session: session, allowing: [404])
    }

    /// Companion wants `X-Companion: 1` on what changes something (protocol.md › Access): this is the app's own
    /// request, not the page's, so the app sets it
    private func request(_ machine: URL, _ method: String, _ body: Data) -> URLRequest {
        var req = URLRequest(url: machine.appending(path: "api/push/subscribe"), timeoutInterval: Self.timeout)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("1", forHTTPHeaderField: "X-Companion")
        req.httpBody = body
        return req
    }
}
