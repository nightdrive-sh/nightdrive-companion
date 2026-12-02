import Foundation

/// A computer's address: Nightdrive's Companion on it, typed or pasted (Places keeps the list and which one is shown).
/// Who gets in is Tailscale's call (Companion lets in only the computer's own Tailscale user, Nightdrive's
/// config/companion/lib/access.py).
enum Machine {
    /// Companion's port under `tailscale serve` (`nightdrive companion url` prints the whole address)
    static let port = 8443

    enum Problem: Error, Equatable {
        case empty
        case shortName      // "nightdrive": Tailscale's certificate is for the whole name, so https would fail
        case notHTTPS
        case invalid
    }

    /// What the user typed, made an address. A whole URL stays as it is; "computer.tailnet.ts.net" gets https:// and
    /// Companion's port. Only https: Companion is served over Tailscale's HTTPS and nothing else.
    static func address(from text: String) -> Result<URL, Problem> {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return .failure(.empty) }
        if !s.contains("://") { s = "https://" + s }
        guard var parts = URLComponents(string: s), let host = parts.host, !host.isEmpty else {
            return .failure(.invalid)
        }
        // Plain http only for Companion's demo on this device's own loopback (the simulator's, tools/web-sim.sh)
        let loopback = ["127.0.0.1", "localhost", "::1"].contains(host.lowercased())
        if parts.scheme?.lowercased() == "http" && loopback && parts.port != nil {
            parts.scheme = "http"
        } else {
            guard parts.scheme?.lowercased() == "https" else { return .failure(.notHTTPS) }
            guard host.contains(".") else { return .failure(.shortName) }
            if parts.port == nil { parts.port = port }
        }
        parts.host = host.lowercased()
        if parts.path.isEmpty { parts.path = "/" }
        guard let url = parts.url else { return .failure(.invalid) }
        return .success(url)
    }

    /// Whether a page or request belongs to the saved computer: the same scheme, host and port. Anything else (a link in
    /// a session's text) opens in Safari, and gets no microphone.
    static func isSameOrigin(_ url: URL?, as machine: URL) -> Bool {
        guard let url else { return false }
        if url.scheme?.lowercased() == AppScheme.scheme { return url.host?.lowercased() == appURL(machine).host }
        return url.scheme?.lowercased() == machine.scheme?.lowercased()
            && url.host?.lowercased() == machine.host?.lowercased()
            && (url.port ?? 443) == (machine.port ?? 443)
    }

    /// Where the app opens the computer's page from its own copy (#4071): `nightdrive://<host>-<port>/`, an origin per
    /// computer, so each page keeps its own storage (WebCopy, AppScheme)
    static func appURL(_ machine: URL) -> URL {
        let host = (machine.host ?? "computer").lowercased()
        return URL(string: "\(AppScheme.scheme)://\(host)-\(machine.port ?? 443)/")!
    }
}

extension Machine.Problem {
    var message: String {
        switch self {
        case .empty: "Type or paste the computer's address."
        case .shortName: "Use the whole name, as Settings › Companion shows it: computer.tailnet.ts.net"
        case .notHTTPS: "Companion's address starts with https://"
        case .invalid: "That isn't an address."
        }
    }
}
