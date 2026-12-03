import Foundation

extension InboxCopy {
    /// Which messages a list shows, and what its answer says of it (Companion's protocol.md › Inbox, #4256, #4262):
    /// the inbox's (not archived) or with `archived=1` the archive's, and with `q` only those with every word of it in
    /// the title, text, sender or task number, case aside: the window's sidebar and search, as `inbox list --archived
    /// --search` (config/inbox/query.py matches_search) and Companion's lib/inbox.py list.
    struct Listing: Sendable {
        var since: String?
        var archived = false
        /// The words as asked, spaces folded ("" none)
        var query = ""

        /// From the request's query (its name → value)
        init(query value: (String) -> String?) {
            since = value("since").flatMap { $0.isEmpty ? nil : $0 }
            archived = value("archived") == "1"
            query = Self.fold(value("q") ?? "")
        }

        /// Spaces folded, as " ".join(query.split())
        static func fold(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }

        var words: [String] { query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init) }

        func shows(_ m: InboxJSON) -> Bool {
            m.isSet("archived_at") == archived && Self.matches(m, words)
        }

        /// The version of what this list shows: the copy's stamp, and which list it is, so a since= from another never
        /// answers same (lib/inbox.py scoped)
        func version(_ stamp: String) -> String {
            guard archived || !query.isEmpty else { return stamp }
            return stamp + "-" + String(format: "%08x", Self.crc32(Data("\(archived ? 1 : 0)|\(query)".utf8)))
        }

        /// What the answer says of the list, so the page knows this answerer has the archive and the search
        var said: [String: Any] { ["archived": archived, "query": query] }

        /// Every word somewhere in its title, text, sender or task number (query.py matches_search)
        static func matches(_ m: InboxJSON, _ words: [String]) -> Bool {
            guard !words.isEmpty else { return true }
            let task = m.isSet("task") ? "#\(m["task"]!)" : ""
            let hay = [m.string("title") ?? "", m.string("body") ?? "",
                       label(m["from"] as? [String: Any] ?? [:]), task].joined(separator: " ").lowercased()
            return words.allSatisfy { hay.contains($0) }
        }

        /// The sender's short line, as config/inbox/sender.py label: "#3132 Claude Inbox · dotfiles", "Recorder", "a
        /// command in ~/x" (the computer's home as ~: any /home/NAME or /Users/NAME here, the app not knowing whose)
        static func label(_ s: [String: Any]) -> String {
            let str = { (k: String) in s[k] as? String ?? "" }
            switch str("kind") {
            case "claude":
                var parts = [str("name").isEmpty ? "Claude " + String(str("session").prefix(8)) : str("name"),
                             str("project")]
                if !["", "default"].contains(str("account")) { parts.append(str("account")) }
                return parts.filter { !$0.isEmpty }.joined(separator: " · ")
            case "app":
                return str("app").isEmpty ? "an app" : str("app")
            default:
                let dir = str("dir").isEmpty ? "?" : str("dir")
                let home = dir.range(of: "^/(home|Users)/[^/]+", options: .regularExpression)
                return "a command in " + (home.map { dir.replacingCharacters(in: $0, with: "~") } ?? dir)
            }
        }

        /// zlib.crc32, so a list's version reads as the computer's
        static func crc32(_ data: Data) -> UInt32 {
            var c: UInt32 = 0xFFFF_FFFF
            for b in data {
                c ^= UInt32(b)
                for _ in 0..<8 { c = c & 1 != 0 ? (c >> 1) ^ 0xEDB8_8320 : c >> 1 }
            }
            return ~c
        }
    }
}
