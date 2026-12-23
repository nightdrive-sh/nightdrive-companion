import Foundation

/// A feed's texts, dates and lengths as Nightdrive's plugins/podcasts/lib/podfeed.py reads them. What is made of them here
/// is only shown on this device (a podcast looked at before subscribing), so they needn't agree to the letter.
enum PodcastText {
    static let about = 1000         // characters of a description
    static let line = 300           // of a title or a name

    /// HTML or text as plain text of at most `most` characters, on one line or in paragraphs
    static func plain(_ text: String?, _ most: Int, lines: Bool = false) -> String {
        var s = text ?? ""
        if s.contains("<") {
            for (pattern, with) in [("(?is)<(script|style)\\b.*?</\\1\\s*>", " "), ("(?i)</?(p|br|div|li|ul|ol|h[1-4]|tr|blockquote)\\b[^>]*>", "\n"),
                                    ("<[^>]*>", "")] {
                s = s.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
            }
        }
        if s.contains("&") { s = unescaped(s) }
        let rows = lines ? s.components(separatedBy: .newlines) : [s]
        s = rows.map { $0.components(separatedBy: .whitespacesAndNewlines.union(.controlCharacters)).filter { !$0.isEmpty }.joined(separator: " ") }
            .filter { !$0.isEmpty }.joined(separator: "\n")
        guard s.count > most else { return s }
        var cut = s.prefix(most - 1)
        if let space = cut.lastIndex(where: \.isWhitespace) { cut = cut[..<space] }
        return cut.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:–-")) + "…"
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—", "hellip": "…",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "bull": "•", "middot": "·", "copy": "©", "reg": "®", "trade": "™",
        "auml": "ä", "ouml": "ö", "aring": "å", "Auml": "Ä", "Ouml": "Ö", "Aring": "Å", "uuml": "ü", "Uuml": "Ü", "eacute": "é",
        "egrave": "è", "agrave": "à", "aacute": "á", "ntilde": "ñ", "ccedil": "ç", "szlig": "ß", "euro": "€", "pound": "£",
    ]

    /// The entity's text, or nil when it is none that is known. `name`: between & and ;
    static func entity(_ name: some StringProtocol) -> String? {
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let n = digits.first.map { "xX".contains($0) } == true ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            return n.flatMap(Unicode.Scalar.init).map { String($0) }
        }
        return named[String(name)]
    }

    /// The entities each read once, so that &amp;lt; is &lt; and not <
    static func unescaped(_ s: String) -> String {
        var out = "", rest = s[...]
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            if let end = after.prefix(12).firstIndex(of: ";"), let ch = entity(after[..<end]) {
                out += ch
                rest = after[after.index(after: end)...]
            } else {
                out += "&"
                rest = after
            }
        }
        return out + rest
    }

    // MARK: Times

    /// A date (RFC 822, or ISO 8601) in seconds since 1970, 0 when it can't be read
    static func when(_ text: String?) -> Int {
        let s = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return 0 }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        // The day's name is left out: some feeds have it wrong, and then nothing reads the date
        let bare = s.replacingOccurrences(of: "^[A-Za-z]+,?\\s+(?=\\d)", with: "", options: .regularExpression)
        for format in ["d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss zzz", "d MMM yyyy HH:mm Z", "d MMM yyyy HH:mm zzz",
                       "d MMM yyyy HH:mm:ss", "d MMM yy HH:mm:ss Z", "yyyy-MM-dd'T'HH:mm:ssXXXXX", "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX",
                       "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"] {
            f.dateFormat = format
            if let d = f.date(from: bare) { return max(0, Int(d.timeIntervalSince1970)) }
        }
        return 0
    }

    /// itunes:duration (1:02:03, 62:03 or 3723) in seconds, 0 when it says nothing
    static func seconds(_ text: String?) -> Int {
        let s = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.range(of: "^\\d{1,6}(:\\d{1,2}){0,2}(\\.\\d{1,6})?$", options: .regularExpression) != nil else { return 0 }
        return s.split(separator: ".")[0].split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) }
    }
}
