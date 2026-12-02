import Foundation

/// What the page in the app's copy may send on to the computer (Nightdrive #4071): Companion's own API and nothing
/// else. The page asks its own origin (nightdrive://…/api/…, AppScheme), and the app passes the request to the same
/// path on the computer it came from, with only the headers the API reads. Any path under /api/, so the computer's
/// newer requests need no new app; nothing outside it, and no path that could climb out of it.
enum WebAPI {
    static let methods: Set<String> = ["GET", "HEAD", "POST"]
    /// The page's headers the computer is given: X-Companion stays as the page sent it (protocol.md › Access)
    static let requestHeaders = ["Content-Type", "X-Companion", "Range", "Accept", "Last-Event-ID"]
    /// The computer's headers the page is given, beside the copy's own (its Content-Security-Policy …)
    static let responseHeaders = ["Content-Type", "Content-Length", "Content-Range", "Accept-Ranges", "Cache-Control",
                                  "X-Accel-Buffering"]

    /// `path` as it is in the URL, percent-encoded
    static func allows(method: String, path: String) -> Bool {
        guard methods.contains(method.uppercased()), path.hasPrefix("/api/") else { return false }
        let parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        return !path.contains("\\") && !parts.contains { part in
            let p = part.lowercased()
            return p.isEmpty || p == "." || p == ".." || p.contains("%2e%2e") || p.contains("%2f") || p.contains("%5c")
        }
    }

    /// Whether a request is the event stream: it waits for its first byte as long as the computer takes to look
    static func isStream(_ path: String) -> Bool { path == "/api/events" }
}
