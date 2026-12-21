import Foundation

/// The computer's side of the Desktop view (Nightdrive #3185's contract, Companion's server: #4362): it shares one of
/// its screens over VNC on request, on its tailnet address only, with a password made for that start, and stops when
/// asked, when the viewer leaves or after a while idle.
///
///     POST /api/vnc/start {output?}  → {host, port, username?, password, output, outputs: [{name, label?, width?, height?}]}
///     POST /api/vnc/start {mode: "extend", width, height, scale}  → the same, output being the new screen (#4364)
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
        case noExtend               // a Nightdrive whose Desktop can't extend (400/404, or a mirror's answer)
    }

    let machine: URL
    var session: URLSession = .shared

    func start(_ start: DesktopStart) async throws -> Share {
        let (data, status) = try await post("api/vnc/start", start.json())
        // A Nightdrive before #4364 answers extend 400 or 404 (#4364's contract)
        if start.mode == .extend, status == 400 || status == 404 { throw Failure.noExtend }
        try Self.check(status, data)
        let share = try Self.share(from: data, machine: machine)
        // …or reads no mode at all and shares one of its own screens: not what was asked for
        if start.mode == .extend, DesktopStart.mirrored(answer: data, output: share.output, outputs: share.outputs.map(\.name)) {
            await stop()
            throw Failure.noExtend
        }
        return share
    }

    func stop() async {
        _ = try? await post("api/vnc/stop", Data("{}".utf8))
    }

    private func post(_ path: String, _ body: Data) async throws -> (Data, Int) {
        var req = URLRequest(url: machine.appending(path: path), timeoutInterval: Self.timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("1", forHTTPHeaderField: "X-Companion")
        req.httpBody = body
        do {
            // The computer's answer only: a redirect elsewhere isn't followed (SameOriginRedirects)
            let (data, response) = try await session.data(for: req, delegate: SameOriginRedirects.shared)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            throw Failure.off(WebNavigation.words(for: error as NSError))
        }
    }

    private static func check(_ status: Int, _ data: Data) throws {
        if status == 404 { throw Failure.old }
        guard (200..<300).contains(status) else {
            let said = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw Failure.refused(said ?? WebNavigation.refusal(status))
        }
    }

    /// The start's answer. A missing host is the computer's own name (the address the app reached it at), another host
    /// must be the computer's (ShareHost); outputs may be names alone or objects.
    static func share(from data: Data, machine: URL) throws -> Share {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let port = (o["port"] as? NSNumber)?.intValue, (1...65535).contains(port),
              let password = o["password"] as? String else {
            throw Failure.refused("The computer's answer wasn't a screen to show.")
        }
        let host = (o["host"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? machine.host ?? ""
        // The password and the user's taps and keys go only to the computer itself (ShareHost, #5623)
        guard ShareHost.allowed(host, machine: machine) else {
            throw Failure.refused("The computer named another machine for its screen (\(host)), so the app didn't connect.")
        }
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
