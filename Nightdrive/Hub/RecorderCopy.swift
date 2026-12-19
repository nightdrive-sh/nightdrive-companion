import Foundation

/// The recordings made in the app and the transcripts that came back (Nightdrive #5511, Companion's protocol.md ›
/// Recorder): what `GET /api/recorder` and `/api/recorder/NAME` answer in the app, the same JSON as the computer's
/// config/companion/lib/recorderview.py.
///
/// - A recording is `NAME.m4a` in its own folder (`root`, Application Support/Recordings) with `NAME.json` (its length,
///   when it was made, how it goes on) beside it: it stays here to play, whatever happens to its copy on the way.
/// - With a Hub, saving one also writes the queue's copy, `recorder-in/<device>/NAME.m4a`, which the sync sends when the
///   Hub answers (RecorderInRule). On the Hub: `sent`; gone from the copy (a computer took it in and deleted it):
///   `transcribing`; its `NAME.txt` in the copy of Recorder's collection (RecorderTextRule): `done`.
/// - With no Hub the app posts it to the computer (RecorderSender), which marks it `delivered` and keeps its transcript
///   as `NAME.txt` beside it once the computer has one.
/// - The computers' other transcripts are listed too (`phone` false), with nothing here to play.
final class RecorderCopy: @unchecked Sendable {
    static let snippet = 160

    struct Meta: Codable, Equatable {
        var seconds: Double
        var made: Double
        /// Its copy went into the Hub's queue
        var hub = false
        /// The computer took it in (no Hub: RecorderSender's post answered)
        var delivered = false
    }

    struct Problem: Error, LocalizedError {
        let message: String
        var status = 404
        var errorDescription: String? { message }
    }

    typealias Write = @Sendable (String, Data) async throws -> Void
    typealias Remove = @Sendable (String) async -> Void

    let root: URL
    let folder: HubFolder
    /// This device's folder in `recorder-in`: its kind and a random id kept for it ("iPhone-3f2a1c")
    let deviceID: String
    /// What a recording's name ends with: "iPhone", "iPad"
    let deviceName: String
    private let lock = NSLock()

    init(root: URL, folder: HubFolder, deviceID: String, deviceName: String) {
        self.root = root
        self.folder = folder
        self.deviceID = deviceID
        self.deviceName = deviceName
    }

    // MARK: Names

    /// "2026-12-20 09.14 iPhone", or "… (2)" when that is taken: no computer's recording has such a name
    static func name(at date: Date, device: String, taken: (String) -> Bool) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm"
        let base = "\(f.string(from: date)) \(device)"
        var name = base, n = 1
        while taken(name) {
            n += 1
            name = "\(base) (\(n))"
        }
        return name
    }

    /// A name the page sent: one plain file name of a recording here, or nil
    static func plain(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\0") && name.count <= 160
    }

    func file(_ name: String, _ ext: String) -> URL { root.appendingPathComponent(name + ext) }
    func outboxPath(_ name: String) -> String { "\(deviceID)/\(name).m4a" }

    // MARK: Saving

    /// A recording made: moved here from `made`, its meta written, and its copy queued for the Hub when there is one.
    /// Returns its name.
    @discardableResult
    func add(_ made: URL, seconds: Double, at date: Date, hub: Bool, write: Write) async throws -> String {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let name: String = lock.withLock {
            Self.name(at: date, device: deviceName) { FileManager.default.fileExists(atPath: file($0, ".m4a").path) }
        }
        try FileManager.default.moveItem(at: made, to: file(name, ".m4a"))
        var meta = Meta(seconds: seconds, made: date.timeIntervalSince1970)
        try saveMeta(name, meta)
        // Kept from here on: a queue that refused it (a full disk) is tried again by settle, never said lost
        if hub, let data = try? Data(contentsOf: file(name, ".m4a"), options: .mappedIfSafe),
           (try? await write(outboxPath(name), data)) != nil {
            meta.hub = true
            try? saveMeta(name, meta)
        }
        return name
    }

    /// The Hub set after recordings were made without it: those the computer hasn't had go into the Hub's queue
    func settle(hub: Bool, write: Write) async {
        guard hub else { return }
        for name in own() {
            guard var meta = meta(name), !meta.hub, !meta.delivered,
                  let data = try? Data(contentsOf: file(name, ".m4a"), options: .mappedIfSafe) else { continue }
            guard (try? await write(outboxPath(name), data)) != nil else { continue }
            meta.hub = true
            try? saveMeta(name, meta)
        }
    }

    func meta(_ name: String) -> Meta? {
        HubFolder.read(file(name, ".json")).flatMap { try? JSONDecoder().decode(Meta.self, from: $0) }
    }

    func saveMeta(_ name: String, _ meta: Meta) throws {
        try HubFolder.write(file(name, ".json"), JSONEncoder().encode(meta))
    }

    // MARK: Reading

    /// This device's recordings by name
    func own() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { $0.hasSuffix(".m4a") && !$0.hasPrefix(".") }.map { String($0.dropLast(4)) }
    }

    /// The transcript of `name`: the computer's from the Hub's copy, else the one kept here (no Hub)
    func transcript(_ name: String) -> String? {
        let read = { (url: URL) in HubFolder.read(url).map { String(decoding: $0, as: UTF8.self) } }
        return read(folder.file(RecorderTextRule.collection, name + ".txt")) ?? read(file(name, ".txt"))
    }

    func state(_ name: String, _ meta: Meta?, text: String?) -> String {
        if text != nil { return "done" }
        guard let meta else { return "waiting" }
        if meta.hub {
            let path = outboxPath(name)
            guard FileManager.default.fileExists(atPath: folder.file(RecorderInRule.collection, path).path) else {
                return "transcribing"
            }
            let sent = HubManifest.load(folder, RecorderInRule.collection).entry(path)?.h != nil
            return sent ? "sent" : "waiting"
        }
        return meta.delivered ? "transcribing" : "waiting"
    }

    func entry(_ name: String) -> (json: [String: Any], text: String?)? {
        guard Self.plain(name) else { return nil }
        let text = transcript(name)
        let ownFile = FileManager.default.fileExists(atPath: file(name, ".m4a").path)
        if ownFile {
            let meta = meta(name)
            let enc = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name
            return (["name": name, "seconds": meta?.seconds ?? 0, "made": Int(meta?.made ?? 0),
                     "state": state(name, meta, text: text), "snippet": Self.snippet(text),
                     "audio": "/api/recorder/\(enc)/audio", "phone": true], text)
        }
        guard let text else { return nil }
        let url = folder.file(RecorderTextRule.collection, name + ".txt")
        let made = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return (["name": name, "seconds": NSNull(), "made": Int(made?.timeIntervalSince1970 ?? 0), "state": "done",
                 "snippet": Self.snippet(text), "audio": NSNull(), "phone": false], text)
    }

    /// Every recording, this device's and the computers' transcribed ones, newest first
    func list() -> [[String: Any]] {
        let texts = ((try? FileManager.default.contentsOfDirectory(atPath: folder.files(RecorderTextRule.collection).path)) ?? [])
            .filter { $0.hasSuffix(".txt") && !$0.hasPrefix(".") }.map { String($0.dropLast(4)) }
        let names = Set(own()).union(texts)
        return names.compactMap { entry($0)?.json }.sorted { ($0["made"] as? Int ?? 0) > ($1["made"] as? Int ?? 0) }
    }

    func show(_ name: String) throws -> [String: Any] {
        guard let e = entry(name) else { throw Problem(message: "No such recording") }
        var out = e.json
        out["transcript"] = e.text ?? NSNull()
        return out
    }

    func audio(_ name: String) -> URL? {
        guard Self.plain(name) else { return nil }
        let url = file(name, ".m4a")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// This device's copy goes, with its queue's copy when it hadn't gone yet; a computer keeps what it took in
    func delete(_ name: String, remove: Remove) async throws {
        guard Self.plain(name), FileManager.default.fileExists(atPath: file(name, ".m4a").path) else {
            throw Problem(message: "No such recording here")
        }
        if meta(name)?.hub == true,
           FileManager.default.fileExists(atPath: folder.file(RecorderInRule.collection, outboxPath(name)).path) {
            await remove(outboxPath(name))
        }
        for ext in [".m4a", ".json", ".txt"] { HubFolder.remove(file(name, ext)) }
    }

    // MARK: Without a Hub (RecorderSender)

    /// Those the computer hasn't had yet, oldest first
    func undelivered() -> [String] {
        own().compactMap { n in meta(n).map { (n, $0) } }.filter { !$0.1.hub && !$0.1.delivered }
            .sorted { $0.1.made < $1.1.made }.map(\.0)
    }

    /// Those the computer took in that have no transcript here yet
    func awaitingText() -> [String] {
        own().filter { n in meta(n).map { $0.delivered && !$0.hub } == true && transcript(n) == nil }
    }

    func delivered(_ name: String) {
        guard var m = meta(name) else { return }
        m.delivered = true
        try? saveMeta(name, m)
    }

    func keepText(_ name: String, _ text: String) {
        try? HubFolder.write(file(name, ".txt"), Data(text.utf8))
    }

    // MARK: Text

    /// The transcript's first words, its "[mm:ss]" marks left out (recorderview.py's snippet)
    static func snippet(_ text: String?) -> String {
        let lines = (text ?? "").split(whereSeparator: \.isNewline).map { line -> String in
            var s = Substring(line).drop { $0 == " " }
            if s.first == "[", let end = s.firstIndex(of: "]"),
               s[s.index(after: s.startIndex)..<end].allSatisfy({ $0.isNumber || $0 == ":" }) {
                s = s[s.index(after: end)...]
            }
            return s.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        let words = lines.joined(separator: " ")
        guard words.count > snippet else { return words }
        let cut = String(words.prefix(snippet))
        return (cut.range(of: " ", options: .backwards).map { String(cut[..<$0.lowerBound]) } ?? cut) + "…"
    }
}
