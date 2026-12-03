import CryptoKit
import Foundation

/// The page's Inbox view from the app's own copy of the inbox (Nightdrive #4246, #4075): what Companion's protocol.md ›
/// Inbox says `GET /api/inbox`, `/api/inbox/ID`, `/api/inbox/ID/files/NAME` and `POST /api/inbox/ID/read|unread|
/// archive|unarchive` answer, the same JSON as the computer's config/companion/lib/inbox.py (message.json's own fields),
/// read from and written to the copy (HubFolder's files/inbox), which the sync takes to the Hub. So a message opens
/// with the computer off, its pictures too, and a mark made with no network waits in the copy until the Hub answers.
///
/// A mark changes its field alone, never `updated` (the Hub's merge takes the sender's fields by it), and keeps the
/// first time. Each message.json's read is kept until its size or time changes: the page looks every 5 s.
final class InboxCopy: @unchecked Sendable {
    static let limit = 100      // messages a list gives: the newest, as lib/inbox.py's LIMIT
    /// The window's own fields, which message.json doesn't have but a list never sends (inbox.py NOT_SENT)
    static let notSent: Set<String> = ["folder", "sender", "elsewhere", "archived"]

    struct Problem: Error, LocalizedError {
        let message: String
        var status = 404
        var errorDescription: String? { message }
    }

    /// The copy's writes go through the engine, which sends them (HubEngine.write)
    typealias Write = @Sendable (String, Data) async throws -> Void

    /// Which messages a list shows, and what its answer says of it: the inbox's, not archived. The list's query lives
    /// here alone, so the archive and the search (?archived=1, ?q=, #4262) are added in this one place: their fields
    /// from the request, shows(), version() and said
    struct Listing: Sendable {
        var since: String?

        /// From the request's query (its name → value)
        init(query: (String) -> String?) {
            since = query("since").flatMap { $0.isEmpty ? nil : $0 }
        }

        func shows(_ m: InboxJSON) -> Bool { !m.isSet("archived_at") }
        /// The version of what this list shows: the copy's stamp (a list of its own scopes it, so a since= from
        /// another never answers same)
        func version(_ stamp: String) -> String { stamp }
        /// What the answer says of the list: nothing yet, so the page shows no archive and searches its own rows
        var said: [String: Any] { [:] }
    }

    let root: URL
    private let lock = NSLock()
    private var parsed: [String: (stamp: [Double], msg: InboxJSON)] = [:]

    init(root: URL) {
        self.root = root
    }

    // MARK: Reading

    struct File {
        let id: String
        let url: URL
        let modified: Date
        let size: Int
        var stamp: [Double] { [modified.timeIntervalSince1970, Double(size)] }
    }

    /// Every message's message.json in the copy, by id
    func scan() -> [File] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return [] }
        return names.sorted().compactMap { id in
            guard InboxRule.isID(id) else { return nil }
            let url = root.appendingPathComponent(id).appendingPathComponent(InboxRule.message)
            guard let a = try? fm.attributesOfItem(atPath: url.path), a[.type] as? FileAttributeType == .typeRegular else {
                return nil
            }
            return File(id: id, url: url, modified: a[.modificationDate] as? Date ?? .distantPast,
                        size: (a[.size] as? NSNumber)?.intValue ?? 0)
        }
    }

    /// The message, read again only when its time or size changed; nil when it can't be read (one broken file
    /// shouldn't hide the rest)
    private func load(_ f: File) -> InboxJSON? {
        lock.lock()
        if let p = parsed[f.id], p.stamp == f.stamp { lock.unlock(); return p.msg }
        lock.unlock()
        guard let data = HubFolder.read(f.url), let msg = InboxJSON(data) else { return nil }
        lock.lock()
        parsed[f.id] = (f.stamp, msg)
        lock.unlock()
        return msg
    }

    /// Changes with any message: its id, time and size
    static func stamp(_ files: [File]) -> String {
        var h = SHA256()
        for f in files { h.update(data: Data("\(f.id):\(f.modified.timeIntervalSince1970):\(f.size)\n".utf8)) }
        return String(h.finalize().map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    /// The most recently updated first (`updated`, else `at`; then the id), as store.messages
    static func newestFirst(_ a: InboxJSON, _ b: InboxJSON) -> Bool {
        let ka = a.string("updated").flatMap { $0.isEmpty ? nil : $0 } ?? a.string("at") ?? ""
        let kb = b.string("updated").flatMap { $0.isEmpty ? nil : $0 } ?? b.string("at") ?? ""
        return ka != kb ? ka > kb : (a.string("id") ?? "") > (b.string("id") ?? "")
    }

    /// `{ version, messages, total, unread, source }`, or `{ version, same }` while `since` is still the version.
    /// total and unread are the inbox's, whatever the list shows
    func list(_ listing: Listing) -> [String: Any] {
        let files = scan()
        let version = listing.version(Self.stamp(files))
        if let since = listing.since, since == version { return ["version": version, "same": true] }
        let all = files.compactMap(load).sorted(by: Self.newestFirst)
        let inbox = all.filter { !$0.isSet("archived_at") }
        let rows = all.filter(listing.shows).prefix(Self.limit).map(Self.row)
        var out: [String: Any] = ["version": version, "messages": Array(rows), "total": inbox.count,
                                  "unread": inbox.filter { !$0.isSet("read") }.count, "source": "app"]
        out.merge(listing.said) { _, new in new }
        return out
    }

    /// A list's row: message.json's fields but body, its files and buttons as counts
    static func row(_ m: InboxJSON) -> [String: Any] {
        var out = m.dictionary.filter { $0.key != "body" && !notSent.contains($0.key) }
        out["attachments"] = (m["attachments"] as? [Any])?.count ?? 0
        out["actions"] = (m["actions"] as? [Any])?.count ?? 0
        return out
    }

    /// The message's id, checked: one of the copy's, with its message.json
    private func message(_ id: String) throws -> (InboxJSON, URL) {
        let folder = root.appendingPathComponent(id)
        let url = folder.appendingPathComponent(InboxRule.message)
        guard InboxRule.isID(id), let data = HubFolder.read(url), let msg = InboxJSON(data) else {
            throw Problem(message: "No such message")
        }
        return (msg, folder)
    }

    /// The message whole: its files as the page's addresses, its buttons whole (a run's command as one line)
    func show(_ id: String) throws -> [String: Any] {
        let (m, _) = try message(id)
        var out = m.dictionary.filter { !Self.notSent.contains($0.key) }
        out["attachments"] = (m["attachments"] as? [Any] ?? []).compactMap { f -> [String: Any]? in
            guard let f = f as? [String: Any], let name = f["name"] as? String, !name.isEmpty else { return nil }
            return ["name": name, "type": f["type"] as? String ?? "", "size": f["size"] as? Int ?? 0,
                    "url": "/api/inbox/\(id)/files/\(Self.quote(name))"]
        }
        if let actions = m["actions"] as? [Any] {
            out["actions"] = actions.compactMap { a -> [String: Any]? in
                guard var a = a as? [String: Any] else { return nil }
                if a["kind"] as? String == "run", let argv = a["argv"] as? [String] { a["line"] = Self.shellLine(argv) }
                return a
            }
        }
        return out
    }

    /// (file, type) of one of the message's files: only one it lists, in its own folder
    func file(_ id: String, _ name: String) throws -> (URL, String) {
        let (m, folder) = try message(id)
        let listed = (m["attachments"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
            .first { $0["name"] as? String == name }
        let url = folder.appendingPathComponent(name)
        guard let listed, !name.isEmpty, !name.contains("/"), !name.hasPrefix("."), name != InboxRule.message,
              (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeRegular
        else { throw Problem(message: "No such file") }
        let type = (listed["type"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? Self.type(of: name)
        return (url, type)
    }

    // MARK: Marks

    enum Mark: String, CaseIterable {
        case read, unread, archive, unarchive
    }

    /// read, unread, archive or unarchive: that field alone, its first time kept; nothing written when it is so already
    func mark(_ id: String, _ mark: Mark, write: Write) async throws -> [String: Any] {
        var (m, _) = try message(id)
        let field = mark == .read || mark == .unread ? "read" : "archived_at"
        let on = mark == .read || mark == .archive
        let now: Any? = on ? (m.isSet(field) ? m[field] : Self.now()) : nil
        if !InboxJSON.same(now, m[field]) || !m.has(field) {
            m.set(field, now)
            try await write("\(id)/\(InboxRule.message)", m.data)
        }
        return ["ok": true]
    }

    // MARK: Helpers

    /// Now as store.now_iso: ISO 8601 to the second, with the offset (+02:00, never Z)
    static func now(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssxxx"
        return f.string(from: date)
    }

    /// A name in a URL path as Python's urllib.parse.quote: all but letters, digits and _.-~ encoded
    static func quote(_ name: String) -> String {
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-~")
        return name.addingPercentEncoding(withAllowedCharacters: safe) ?? name
    }

    /// argv as one line a shell would take, as Python's shlex.join (cli.py full: a run button's `line`)
    static func shellLine(_ argv: [String]) -> String {
        let safe = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_@%+=:,./-")
        return argv.map { s in
            if s.isEmpty { return "''" }
            if s.allSatisfy(safe.contains) { return s }
            return "'" + s.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
        }.joined(separator: " ")
    }

    static func type(of name: String) -> String {
        let types = ["jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "webp": "image/webp",
                     "gif": "image/gif", "svg": "image/svg+xml", "heic": "image/heic", "pdf": "application/pdf",
                     "txt": "text/plain", "md": "text/markdown", "json": "application/json", "mp3": "audio/mpeg",
                     "m4a": "audio/mp4", "ogg": "audio/ogg", "opus": "audio/ogg", "wav": "audio/wav",
                     "mp4": "video/mp4", "mov": "video/quicktime", "webm": "video/webm"]
        return types[(name as NSString).pathExtension.lowercased()] ?? "application/octet-stream"
    }

    /// (start, end) inclusive for a Range header, nil for the whole file, as Companion's media.py byte_range: one
    /// range of bytes only (several, or another unit, get the whole file). Throws when it starts past the end (416)
    struct PastTheEnd: Error {}

    static func byteRange(_ header: String?, size: Int) throws -> (Int, Int)? {
        let h = (header ?? "").trimmingCharacters(in: .whitespaces)
        guard h.hasPrefix("bytes=") else { return nil }
        let spec = h.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let digits = { (s: Substring) in s.allSatisfy { $0.isASCII && $0.isNumber } }
        guard spec.count == 2, digits(spec[0]), digits(spec[1]), !(spec[0].isEmpty && spec[1].isEmpty) else { return nil }
        if spec[0].isEmpty {                    // bytes=-500: the last 500
            guard let n = Int(spec[1]), n > 0 else { throw PastTheEnd() }
            return (max(0, size - n), size - 1)
        }
        guard let start = Int(spec[0]) else { return nil }
        let end = spec[1].isEmpty ? size - 1 : min(Int(spec[1]) ?? Int.max, size - 1)
        if start >= size || start > end { throw PastTheEnd() }
        return (start, end)
    }
}
