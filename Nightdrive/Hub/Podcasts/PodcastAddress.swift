import CryptoKit
import Foundation

/// A podcast's addresses and the ids made of them, as Nightdrive's plugins/podcasts/lib/podfeed.py makes them: every
/// device must give the same podcast the same id (cases: the Hub's tests/cases/podcasts_merge.json › ids).
enum PodcastAddress {
    static let longest = 2000       // characters of an address: a longer one is no one's
    private static let schemes = ["feed": "https", "itpc": "https", "pcast": "https", "podcast": "https"]
    private static let keep = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-~%/:=&?+!$,;'@()*[]")

    /// An http(s) address made fit to ask for (ASCII, its host in lower case, no #part), or "" when it isn't one. One
    /// with a password in it (https://me:secret@host/) isn't taken: it would show on every device
    static func web(_ text: String?) -> String {
        let url = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, url.count <= longest, !url.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7f }),
              let sep = url.range(of: "://") else { return "" }
        let scheme = url[..<sep.lowerBound].lowercased()
        guard scheme == "http" || scheme == "https" else { return "" }
        var rest = url[sep.upperBound...]
        if let hash = rest.firstIndex(of: "#") { rest = rest[..<hash] }
        let end = rest.firstIndex { $0 == "/" || $0 == "?" } ?? rest.endIndex
        let netloc = rest[..<end]
        guard !netloc.isEmpty, !netloc.contains("@"),
              // Foundation's own reading of the host: its brackets, its port, a name in another alphabet as IDNA
              let parts = URLComponents(string: "\(scheme)://\(netloc.lowercased())"), var host = parts.encodedHost,
              !host.isEmpty else { return "" }
        if let port = parts.port, port != (scheme == "http" ? 80 : 443) {
            guard (1...65535).contains(port) else { return "" }
            host += ":\(port)"
        }
        let tail = rest[end...]
        let mark = tail.firstIndex(of: "?") ?? tail.endIndex
        let path = tail[..<mark].isEmpty ? "/" : String(tail[..<mark])
        let query = mark == tail.endIndex ? "" : String(tail[tail.index(after: mark)...])
        func quoted(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: keep) ?? "" }
        return "\(scheme)://\(host)\(quoted(path))" + (query.isEmpty ? "" : "?" + quoted(query))
    }

    /// web() of an address a feed gives, a relative one too
    static func joined(_ base: String, _ text: String?) -> String {
        let s = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        if s.range(of: "^[A-Za-z][A-Za-z0-9+.-]*:", options: .regularExpression) != nil { return web(s) }
        guard let u = URL(string: s, relativeTo: URL(string: base)) else { return "" }
        return web(u.absoluteString)
    }

    /// web() of a feed's address as people paste it: feed://host/…, feed:https://…, host/path too
    static func feed(_ text: String?) -> String {
        var url = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let colon = url.firstIndex(of: ":"), let to = schemes[url[..<colon].lowercased()] {
            let rest = url[url.index(after: colon)...]
            let whole = rest.lowercased().hasPrefix("http:") || rest.lowercased().hasPrefix("https:")
            url = whole ? String(rest) : "\(to)://" + rest.drop { $0 == "/" }
        } else if url.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) == nil {
            url = "https://" + url
        }
        return web(url)
    }

    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The podcast's id: 16 hex digits of the SHA-256 of its feed's address without the scheme, so http and https are one
    static func id(_ address: String) -> String {
        let url = feed(address)
        return url.range(of: "://").map { hash(String(url[$0.upperBound...])) } ?? ""
    }

    // MARK: Where the app may ask

    /// Whether a host is on this device, its local network or the tailnet: a feed on the web may not send the app there
    /// (its episodes and pictures are any address its maker wrote). By the name alone: a public name that points there
    /// isn't seen, but such a server answers nothing an episode's player would show
    static func isLocal(host: String) -> Bool {
        let h = host.trimmingCharacters(in: CharacterSet(charactersIn: "[].")).lowercased()
        var v4 = in_addr()
        // inet_aton takes what a URL's host may be written as: 127.1, 0x7f000001, 2130706433
        if inet_aton(h, &v4) != 0 { return isLocal(v4: UInt32(bigEndian: v4.s_addr)) }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, String(h.split(separator: "%").first ?? ""), &v6) == 1 {
            let b = withUnsafeBytes(of: &v6) { Array($0) }
            if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == b[11], b[10] == 0 || b[10] == 0xff {     // ::, ::1, ::ffff:1.2.3.4
                return b[10] == 0 || isLocal(v4: b[12..<16].reduce(0) { $0 << 8 | UInt32($1) })
            }
            return b[0] & 0xfe == 0xfc || (b[0] == 0xfe && b[1] & 0x80 == 0x80) || b[0] == 0xff
        }
        return !h.contains(".") || [".localhost", ".local", ".internal", ".lan", ".home.arpa", ".ts.net"].contains { h.hasSuffix($0) }
    }

    private static func isLocal(v4 a: UInt32) -> Bool {
        let nets: [(UInt32, UInt32)] = [(0x0000_0000, 8), (0x0a00_0000, 8), (0x6440_0000, 10), (0x7f00_0000, 8), (0xa9fe_0000, 16),
                                        (0xac10_0000, 12), (0xc0a8_0000, 16), (0xe000_0000, 3)]
        return nets.contains { net, bits in a >> (32 - bits) == net >> (32 - bits) }
    }

    /// The address as the app asks for it: https, which iOS wants (App Transport Security), as nearly every podcast's
    /// host has it whatever its feed says. One given by number (a computer at home) stays as it is. nil: not to be asked,
    /// a local address in a feed that isn't one (`local`)
    static func ask(_ text: String, local: Bool) -> URL? {
        let url = web(text)
        guard var parts = URLComponents(string: url), let host = parts.host, local || !isLocal(host: host) else { return nil }
        var v4 = in_addr()
        let numbered = inet_aton(host, &v4) != 0 || host.contains(":")
        if parts.scheme == "http", !numbered {
            parts.scheme = "https"
            if parts.port == 80 { parts.port = nil }
        }
        return parts.url
    }
}
