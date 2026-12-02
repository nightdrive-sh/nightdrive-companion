import Foundation

/// The Hub's address as the user types or pastes it: what the Hub's install-server.sh prints, e.g.
/// `https://hub.tailnet.ts.net:8470`. A bare host gets https:// and the Hub's own port. Plain http only for a Hub on
/// this device's own loopback (`python3 -m hub serve --port N`: development, and the simulator's test Hub).
enum HubAddress {
    /// install-server.sh's port under `tailscale serve` (443 is often a web server's already)
    static let port = 8470

    enum Problem: Error, Equatable {
        case empty, shortName, notHTTPS, invalid
    }

    static func parse(_ text: String) -> Result<URL, Problem> {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return .failure(.empty) }
        if !s.contains("://") { s = "https://" + s }
        guard var parts = URLComponents(string: s), let host = parts.host?.lowercased(), !host.isEmpty else {
            return .failure(.invalid)
        }
        let scheme = parts.scheme?.lowercased()
        let loopback = ["127.0.0.1", "localhost", "::1"].contains(host)
        if scheme == "http" {
            guard loopback, parts.port != nil else { return .failure(.notHTTPS) }
        } else {
            guard scheme == "https" else { return .failure(.notHTTPS) }
            guard host.contains(".") || loopback else { return .failure(.shortName) }
            if parts.port == nil { parts.port = port }
        }
        parts.scheme = scheme
        parts.host = host
        // A Hub behind a path prefix keeps it, without the trailing slash (requests add /v1/…)
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        parts.query = nil
        parts.fragment = nil
        guard let url = parts.url else { return .failure(.invalid) }
        return .success(url)
    }
}

extension HubAddress.Problem {
    var message: String {
        switch self {
        case .empty: "Type or paste the Hub's address."
        case .shortName: "Use the whole name, as the Hub's install printed it: hub.tailnet.ts.net"
        case .notHTTPS: "The Hub's address starts with https://"
        case .invalid: "That isn't an address."
        }
    }
}
