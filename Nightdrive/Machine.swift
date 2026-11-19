import Foundation

/// The computer the app shows: the address of Nightdrive's Companion on it, typed or pasted at first launch (pairing by
/// QR comes later). It is kept in UserDefaults: an address on the user's own tailnet isn't a secret, and who gets in is
/// Tailscale's call (Companion lets in only the computer's own Tailscale user, Nightdrive's config/companion/lib/access.py).
enum Machine {
    /// Companion's port under `tailscale serve` (`nightdrive companion url` prints the whole address)
    static let port = 8443
    private static let key = "machine.url"

    static var saved: URL? {
        get { UserDefaults.standard.string(forKey: key).flatMap(URL.init(string:)) }
        set { UserDefaults.standard.set(newValue?.absoluteString, forKey: key) }
    }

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
        guard parts.scheme?.lowercased() == "https" else { return .failure(.notHTTPS) }
        guard host.contains(".") else { return .failure(.shortName) }
        if parts.port == nil { parts.port = port }
        parts.host = host.lowercased()
        if parts.path.isEmpty { parts.path = "/" }
        guard let url = parts.url else { return .failure(.invalid) }
        return .success(url)
    }

    /// Whether a page or request belongs to the saved computer: the same scheme, host and port. Anything else (a link in
    /// a session's text) opens in Safari, and gets no microphone.
    static func isSameOrigin(_ url: URL?, as machine: URL) -> Bool {
        guard let url else { return false }
        return url.scheme?.lowercased() == machine.scheme?.lowercased()
            && url.host?.lowercased() == machine.host?.lowercased()
            && (url.port ?? 443) == (machine.port ?? 443)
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
