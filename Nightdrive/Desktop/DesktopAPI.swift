import Foundation

/// The computer's side of the Desktop view (Nightdrive #3185's contract, Companion's server: #4362): it shares one of
/// its screens over VNC on request, on its tailnet address only, with a password made for that start, and stops when
/// asked, when the viewer leaves or after a while idle.
///
///     POST /api/vnc/start {output?}  → {host, port, username?, password, output, outputs: [{name, label?, width?, height?}]}
///     POST /api/vnc/stop  {}         → {ok}
///
/// These are the app's own requests, not the page's, so the app sets `X-Companion: 1` (protocol.md › Access).
@MainActor
struct DesktopAPI {
    static let timeout: TimeInterval = 10

    /// Where to connect and how to sign in, for this start only
    struct Share: Equatable, Sendable {
        let host: String
        let port: UInt16
        /// wayvnc's user (Apple Diffie-Hellman wants one); empty when the server asks for a password alone
        let username: String
        let password: String
        /// The screen shared, and the ones that could be
        let output: String
        let outputs: [Output]
    }

    struct Output: Equatable, Hashable, Sendable, Identifiable {
        let name: String            // the compositor's: eDP-1, DP-2
        let label: String           // for the picker: "Built-in", the monitor's model, or the name
        var id: String { name }
    }

    enum Failure: Error, Equatable {
        case off(String)            // the computer doesn't answer: why, in words
        case refused(String)        // it answered no: its reason
        case old                    // a Nightdrive without the Desktop (404)
    }

    let machine: URL
    var session: URLSession = .shared

    func start(output: String? = nil) async throws -> Share {
        var body: [String: String] = [:]
        if let output { body["output"] = output }
        let data = try await post("api/vnc/start", body)
        return try Self.share(from: data, machine: machine)
    }

    func stop() async {
        _ = try? await post("api/vnc/stop", [:])
    }

    private func post(_ path: String, _ body: [String: String]) async throws -> Data {
        var req = URLRequest(url: machine.appending(path: path), timeoutInterval: Self.timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("1", forHTTPHeaderField: "X-Companion")
        req.httpBody = try JSONEncoder().encode(body)
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw Failure.off(WebNavigation.words(for: error as NSError))
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw Failure.old }
        guard (200..<300).contains(status) else {
            let said = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw Failure.refused(said ?? WebNavigation.refusal(status))
        }
        return data
    }

    /// The start's answer. A missing host is the computer's own name (the address the app reached it at); outputs may
    /// be names alone or objects.
    static func share(from data: Data, machine: URL) throws -> Share {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let port = (o["port"] as? NSNumber)?.intValue, (1...65535).contains(port),
              let password = o["password"] as? String else {
            throw Failure.refused("The computer's answer wasn't a screen to show.")
        }
        let host = (o["host"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? machine.host ?? ""
        let outputs: [Output] = (o["outputs"] as? [Any] ?? []).compactMap { item in
            if let name = item as? String { return Output(name: name, label: name) }
            guard let d = item as? [String: Any], let name = d["name"] as? String, !name.isEmpty else { return nil }
            let label = (d["label"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? name
            return Output(name: name, label: label)
        }
        let output = o["output"] as? String ?? outputs.first?.name ?? ""
        return Share(host: host, port: UInt16(port), username: o["username"] as? String ?? "", password: password,
                     output: output, outputs: outputs)
    }
}
