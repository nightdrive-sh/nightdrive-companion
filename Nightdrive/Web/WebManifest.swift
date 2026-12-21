import Foundation

/// Companion's list of its page's files (Nightdrive's config/companion/lib/webfiles.py; protocol.md › The app's copy):
/// `GET /api/app/manifest` → each file the page loads, by the name it is served at (`app.js`, `fonts/inter`), with its
/// sha256, size and Content-Type; the headers every one is served with (the Content-Security-Policy); the page's
/// first file; and a version, which the state's `web` carries too.
struct WebManifest: Codable, Sendable, Equatable {
    struct Entry: Codable, Sendable, Equatable {
        let sha256: String
        let size: Int
        let type: String
    }

    let version: String
    let index: String
    let files: [String: Entry]
    let headers: [String: String]

    /// A name the copy can keep as a file: relative, no empty, `.` or `..` part, nothing hidden (the copy's own
    /// `.manifest.json` beside them), no backslash. No `:`, `?` or `#` either: the name is fetched as a URL relative to
    /// the computer (WebCopy.request), where "https:other/x" would be another scheme and host and "a?b" a query
    static func isSafe(_ name: String) -> Bool {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        return !name.isEmpty && !name.contains(where: { "\\:?#".contains($0) })
            && !parts.contains { $0.isEmpty || $0.hasPrefix(".") }
    }

    var isValid: Bool {
        !version.isEmpty && files[index] != nil && files.keys.allSatisfy(Self.isSafe)
    }
}
