import CryptoKit
import Foundation

/// The page's Notes view from the app's own copy of `~/Notes` (Nightdrive #4074): what Companion's protocol.md › Notes
/// says `GET /api/notes`, `/api/notes/search|note|file` and `POST /api/notes/save|refile|trash` answer, the same JSON as
/// the computer's config/companion/lib/noteview.py (which goes through the `notes` command), read from and written to
/// the copy (HubFolder's files/notes), which the sync takes to the Hub. So the view works with the computer off and with
/// no network: a change waits in the copy until the Hub answers.
///
/// Notes' rules are kept as on the computer (NotesText): a new note is named after its heading, a save is only over the
/// text it began from (expect: its MD5), and refile names a note's file after its title if it was named after the one
/// it had. Each note's read is kept until its size or time changes, so the page's look every few seconds costs a stat each.
final class NotesCopy: @unchecked Sendable {
    static let searchLimit = 100
    static let matchLines = 3
    static let textMax = 1_000_000
    static let untitled = "Untitled"

    struct Problem: Error, LocalizedError {
        let message: String
        var status = 400
        var errorDescription: String? { message }
    }

    /// A save that lost to one made elsewhere: the note as it is now (409)
    struct Conflict: Error {
        let note: [String: Any]
    }

    /// The copy's writes go through the engine, which sends them (HubEngine.write, remove)
    struct Change: Sendable {
        let write: @Sendable (String, Data) async throws -> Void
        let remove: @Sendable (String) async -> Void
    }

    let root: URL
    private let lock = NSLock()
    private var parsed: [String: (stamp: [Double], brief: [String: Any], text: String)] = [:]

    init(root: URL) {
        self.root = root
    }

    static func md5(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated(unsafe) private static let iso: ISO8601DateFormatter = {   // only read: formatting is thread-safe
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f
    }()

    // MARK: Reading

    struct File {
        let id: String
        let url: URL
        let modified: Date
        let size: Int
    }

    /// Every note (.md, nothing hidden) and every folder in the copy; the notes newest first
    func scan() -> (notes: [File], folders: [String]) {
        var notes: [File] = [], folders: [String] = []
        let fm = FileManager.default
        func walk(_ url: URL, _ rel: String) {
            guard let names = try? fm.contentsOfDirectory(atPath: url.path) else { return }
            for raw in names.sorted() where !raw.hasPrefix(".") {
                let name = HubNames.normalized(raw), child = url.appendingPathComponent(raw)
                let path = rel.isEmpty ? name : "\(rel)/\(name)"
                guard let a = try? fm.attributesOfItem(atPath: child.path), let type = a[.type] as? FileAttributeType else { continue }
                if type == .typeDirectory {
                    folders.append(path)
                    walk(child, path)
                } else if type == .typeRegular, NotesText.isNote(path) {
                    notes.append(File(id: path, url: child, modified: a[.modificationDate] as? Date ?? .distantPast,
                                      size: (a[.size] as? NSNumber)?.intValue ?? 0))
                }
            }
        }
        walk(root, "")
        notes.sort { $0.modified != $1.modified ? $0.modified > $1.modified : $0.id < $1.id }
        return (notes, folders.sorted { $0.lowercased() < $1.lowercased() })
    }

    /// (its row, its text): read again only when its time or size changed
    private func brief(_ f: File) -> (brief: [String: Any], text: String) {
        let stamp = [f.modified.timeIntervalSince1970, Double(f.size)]
        lock.lock()
        if let p = parsed[f.id], p.stamp == stamp { lock.unlock(); return (p.brief, p.text) }
        lock.unlock()
        let text = HubFolder.read(f.url).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let b: [String: Any] = ["id": f.id, "title": NotesText.title(text, path: f.id), "folder": NotesText.folder(of: f.id),
                                "modified": Self.iso.string(from: f.modified), "excerpt": NotesText.excerpt(text),
                                "tags": NotesText.tags(text)]
        lock.lock()
        parsed[f.id] = (stamp, b, text)
        lock.unlock()
        return (b, text)
    }

    static func version(_ s: (notes: [File], folders: [String])) -> String {
        var h = SHA256()
        for d in s.folders { h.update(data: Data("\(d)\n".utf8)) }
        for f in s.notes { h.update(data: Data("\(f.id)\0\(f.modified.timeIntervalSince1970)\0\(f.size)\n".utf8)) }
        return String(h.finalize().map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    /// `{ version, notes, folders, tags, source }`, or `{ version, same }` while `since` is still the version
    func read(since: String? = nil) -> [String: Any] {
        let s = scan()
        let v = Self.version(s)
        if let since, since == v { return ["version": v, "same": true] }
        let notes = s.notes.map { brief($0).brief }
        let homes = notes.map { $0["folder"] as? String ?? "" }
        let under = { (folder: String, sub: String) in sub == folder || sub.hasPrefix(folder + "/") }
        let folders: [[String: Any]] = s.folders.map { f in
            ["path": f, "name": String(f.split(separator: "/").last ?? ""), "depth": f.filter { $0 == "/" }.count,
             "own": homes.filter { $0 == f }.count, "count": homes.filter { under(f, $0) }.count]
        }
        // Each tag once by name (case aside), the first way it is written among the newest notes (tags.py counts)
        var named: [String: String] = [:], counts: [String: Int] = [:]
        for n in notes {
            for t in n["tags"] as? [String] ?? [] {
                let k = t.lowercased()
                if named[k] == nil { named[k] = t }
                counts[k, default: 0] += 1
            }
        }
        let tags = named.keys.sorted().map { ["name": named[$0]!, "count": counts[$0]!] as [String: Any] }
        return ["version": v, "notes": notes, "folders": folders, "tags": tags, "source": "app"]
    }

    /// The notes with every word in the title or the text, each with its first lines that have one (notes.py search)
    func search(_ query: String) -> [String: Any] {
        let q = query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let words = q.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return ["query": "", "notes": [] as [Any]] }
        var found: [[String: Any]] = []
        for f in scan().notes {
            let (b, text) = brief(f)
            let hay = ((b["title"] as? String ?? "") + "\n" + text).lowercased()
            guard words.allSatisfy({ hay.contains($0) }) else { continue }
            let lines = NotesText.lines(text).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { l in !l.isEmpty && words.contains { l.lowercased().contains($0) } }
            found.append(b.merging(["lines": Array(lines.prefix(Self.matchLines))]) { a, _ in a })
            if found.count >= Self.searchLimit { break }
        }
        return ["query": q, "notes": found]
    }

    /// An id the page sent, checked: inside the notes, nothing hidden, a file of that kind that is there
    func checked(_ id: String, picture: Bool = false) throws -> String {
        let path = HubNames.normalized(id.trimmingCharacters(in: .whitespaces))
        guard NotesText.visible(path), picture ? NotesText.isPicture(path) : NotesText.isNote(path) else {
            throw Problem(message: "\"\(id)\" isn't a note's id", status: 404)
        }
        guard HubFolder.read(HubFolder.join(root, path)) != nil else {
            throw Problem(message: "There's no note \(id)", status: 404)
        }
        return path
    }

    /// The note's row with its text as the file has it and the text's MD5
    func note(_ id: String) throws -> [String: Any] {
        let path = try checked(id)
        let url = HubFolder.join(root, path)
        let a = try? FileManager.default.attributesOfItem(atPath: url.path)
        let f = File(id: path, url: url, modified: a?[.modificationDate] as? Date ?? .distantPast,
                     size: (a?[.size] as? NSNumber)?.intValue ?? 0)
        let (b, text) = brief(f)
        return b.merging(["text": text, "md5": Self.md5(text)]) { a, _ in a }
    }

    /// (bytes, type) of a picture in the notes
    func file(_ id: String) throws -> (Data, String) {
        let path = try checked(id, picture: true)
        let ext = (path as NSString).pathExtension.lowercased()
        let types = ["jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "webp": "image/webp", "gif": "image/gif",
                     "bmp": "image/bmp", "tif": "image/tiff", "tiff": "image/tiff", "avif": "image/avif",
                     "heic": "image/heic", "svg": "image/svg+xml"]
        return (HubFolder.read(HubFolder.join(root, path)) ?? Data(), types[ext] ?? "application/octet-stream")
    }

    // MARK: Changes

    /// `{id, text, expect}` the note's whole text, only while it is still the text of `expect`; `{folder, text}` a new
    /// note there, named after its heading. `{ note }` with its new MD5
    func save(_ fields: [String: Any], change: Change) async throws -> [String: Any] {
        guard let text = fields["text"] as? String else { throw Problem(message: "A save needs the note's text") }
        guard text.count <= Self.textMax else { throw Problem(message: "The note is longer than \(Self.textMax) characters") }
        let data = Data(text.utf8)
        guard let id = fields["id"] as? String, !id.isEmpty else {
            let words = String(text.trimmingCharacters(in: .whitespacesAndNewlines).drop { $0 == "#" })
            guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Problem(message: "The new note is empty")
            }
            let folder = try folderPath(fields["folder"] as? String ?? "")
            let path = NotesText.newPath(NotesText.title(text, path: Self.untitled + NotesText.suffix), folder: folder,
                                         root: root)
            try await change.write(path, data)
            return ["note": try note(path).filter { $0.key != "text" }]
        }
        let path = try checked(id)
        guard let expect = fields["expect"] as? String, !expect.isEmpty else {
            throw Problem(message: "A save needs expect, the MD5 of the text it began from")
        }
        let now = try note(path)
        if now["md5"] as? String != expect { throw Conflict(note: now) }
        try await change.write(path, data)
        return ["note": try note(path).filter { $0.key != "text" }]
    }

    /// `{id, was}`: the note's file named after its title, if it was named after `was` (rename.refile): the new name
    /// written first, then the old one goes
    func refile(_ fields: [String: Any], change: Change) async throws -> [String: Any] {
        let path = try checked(fields["id"] as? String ?? "")
        let was = (fields["was"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? Self.untitled
        let n = try note(path)
        let title = n["title"] as? String ?? ""
        let folder = NotesText.folder(of: path)
        let target = NotesText.newPath(title, folder: folder, root: root, keep: path)
        guard NotesText.namedAfter(path, was), target != path, let data = HubFolder.read(HubFolder.join(root, path)) else {
            return ["note": n.filter { $0.key != "text" && $0.key != "md5" }, "renamed": false, "old_id": path]
        }
        try await change.write(target, data)
        await change.remove(path)
        return ["note": try note(target).filter { $0.key != "text" && $0.key != "md5" }, "renamed": true, "old_id": path]
    }

    /// `{id}`: deleted from the copy, a deletion the sync sends; a computer's sync puts it in its trash
    func trash(_ fields: [String: Any], change: Change) async throws -> [String: Any] {
        let path = try checked(fields["id"] as? String ?? "")
        await change.remove(path)
        return ["id": path, "trashed": true]
    }

    /// A folder the page named for a new note: "" the top, nothing hidden
    private func folderPath(_ folder: String) throws -> String {
        let f = HubNames.normalized(folder.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")))
        guard f.isEmpty || NotesText.visible(f) else { throw Problem(message: "\"\(folder)\" isn't a folder's name") }
        return f
    }
}
