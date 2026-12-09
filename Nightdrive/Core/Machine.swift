import Foundation

/// A computer's address: Nightdrive's Companion on it, typed or pasted (Places keeps the list and which one is shown).
/// Who gets in is Tailscale's call (Companion lets in only the computer's own Tailscale user, Nightdrive's
/// config/companion/lib/access.py).
enum Machine {
    /// Companion's port under `tailscale serve` (`nightdrive companion url` prints the whole address)
    static let port = 8443
    /// The scheme of the page's own address in the app (AppScheme serves it)
    static let appScheme = "nightdrive"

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
        guard let url, let scheme = url.scheme, let host = url.host else { return false }
        return isOrigin(scheme: scheme, host: host, port: url.port, of: machine)
    }

    /// Whether an origin (a scheme, a host and a port, nil or 0 for the scheme's default) is the computer's page: from
    /// the computer itself, or from the app's copy of it (nightdrive://<host>-<port>/, which has no port). The
    /// microphone, the speech bridge and staying in the app are only for it.
    static func isOrigin(scheme: String, host: String, port: Int?, of machine: URL) -> Bool {
        let scheme = scheme.lowercased(), host = host.lowercased()
        if scheme == appScheme { return host == appURL(machine).host && (port ?? 0) == 0 }
        return scheme == machine.scheme?.lowercased()
            && host == machine.host?.lowercased()
            && defaultPort(port, scheme) == defaultPort(machine.port, scheme)
    }

    /// A port as the origin means it: none (or 0, WKSecurityOrigin's) is the scheme's own
    private static func defaultPort(_ port: Int?, _ scheme: String) -> Int {
        if let port, port != 0 { return port }
        return scheme == "http" ? 80 : 443
    }

    /// Where the app opens the computer's page from its own copy (#4071): `nightdrive://<host>-<port>/`, an origin per
    /// computer, so each page keeps its own storage (WebCopy, AppScheme)
    static func appURL(_ machine: URL) -> URL {
        let host = (machine.host ?? "computer").lowercased()
        return URL(string: "\(appScheme)://\(host)-\(machine.port ?? 443)/")!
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
