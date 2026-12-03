import Foundation

/// What this device last agreed with the Hub on for one collection, and so what has changed here since: Nightdrive's
/// config/hub/lib/manifest.py, file for file the same rules.
///
/// For each path it holds the version the Hub gave it and the hash of the content this device had then (nil for a
/// deletion), with the Hub's id and the changes cursor. Comparing it with the files tells a sync what to send: a hash
/// that differs is an edit made here, a path that is gone is a deletion made here. It never decides anything about a
/// file it has no entry for: that one is new here, or new to this device.
///
/// A manifest made with another Hub (a new id), or with this Hub before it went back in time (its newest version is
/// older than one this device has seen), is no guide to it, so it starts empty: a fresh sync, which only adds and
/// merges and deletes nothing. The entries it had stay as `before` until that sync is done, to tell which side of a
/// difference is the newer one (HubFresh).
struct HubManifest: Codable, Sendable {
    struct Entry: Codable, Sendable, Equatable {
        var v: Int
        var h: String?
        /// A few contents agreed on before, newest first: what the file was on its way here
        var p: [String]?
    }

    /// Earlier contents remembered per file: enough to know an old copy, small for thousands of files
    static let past = 8

    var server: String?
    var cursor = 0
    var files: [String: Entry] = [:]
    var before: [String: Entry]?

    // MARK: On disk

    static func url(_ folder: HubFolder, _ collection: String) -> URL {
        folder.state.appendingPathComponent("\(collection).json")
    }

    static func load(_ folder: HubFolder, _ collection: String) -> HubManifest {
        guard let data = HubFolder.read(url(folder, collection)),
              let m = try? JSONDecoder().decode(HubManifest.self, from: data) else { return HubManifest() }
        return m
    }

    func save(_ folder: HubFolder, _ collection: String) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        try HubFolder.write(Self.url(folder, collection), try enc.encode(self))
    }

    // MARK: The rules

    /// Makes this the manifest for `server`, whose newest version in the collection is `newest` (nil: not known).
    /// True when it starts over: made with another Hub (or none), or this Hub went back to before what was seen.
    mutating func start(server: String, newest: Int?) -> Bool {
        // Every version this device has from the Hub (the cursor, its own writes' answers) is at most the Hub's newest,
        // unless the Hub went back
        let seen = ([cursor] + files.values.map(\.v)).max() ?? 0
        let wentBack = newest.map { seen > $0 } ?? false
        if self.server == server && !wentBack { return false }
        // A fresh start broken off and started again keeps the entries of the one before it too
        before = (before ?? [:]).merging(files) { _, new in new }
        self.server = server
        cursor = 0
        files = [:]
        return true
    }

    /// The content agreed on last for `path` before a fresh start (a hash), or nil
    func ancestor(_ path: String) -> String? {
        before?[path]?.h
    }

    /// A sync went through: the fresh start, if there was one, is done
    mutating func finish() {
        before = nil
    }

    func entry(_ path: String) -> Entry? {
        files[path]
    }

    mutating func set(_ path: String, version: Int, hash: String?) {
        let old = files[path] ?? before?[path]
        var past = old?.p ?? []
        if let oh = old?.h, oh != hash {
            past = [oh] + past.filter { $0 != oh }
        }
        files[path] = Entry(v: version, h: hash, p: past.isEmpty ? nil : Array(past.prefix(Self.past)))
    }

    mutating func drop(_ path: String) {
        files[path] = nil
    }

    /// [path: hash] of the files this device and the Hub last agreed exist
    var live: [String: String] {
        files.compactMapValues(\.h)
    }

    /// (edited or new here, deleted here) against `local` (HubFolder.scan): what the next sync sends
    func pending(_ local: [String: String]) -> (changed: [String], gone: [String]) {
        let changed = local.filter { files[$0.key]?.h != $0.value }.keys.sorted()
        let gone = live.keys.filter { local[$0] == nil }.sorted()
        return (changed, gone)
    }

    /// How many changes made here wait for the Hub, as the status says it: pending's, but a file this device has as it
    /// was agreed before a fresh start isn't one. The fresh sync agrees on it again (or fetches the Hub's newer one)
    /// without it being an edit, and until that sync is through `files` is empty, which made every file of the copy a
    /// change waiting (Nightdrive #4380).
    func waiting(_ local: [String: String]) -> Int {
        let changed = local.filter { path, h in
            if let e = files[path] { return e.h != h }
            return before?[path]?.h != h
        }
        return changed.count + live.keys.filter { local[$0] == nil }.count
    }
}

/// A fresh start's choice between two different contents of one file (Nightdrive's config/hub/lib/fresh.py).
/// The entry this device had with the Hub before tells them apart: the Hub's content is one agreed before, so the Hub's
/// is old (ours); this device's is still the one agreed last and the Hub's is new to it (the Hub's); else both kept.
enum HubFresh {
    enum Way { case ours, hubs, both }

    static func choose(before: HubManifest.Entry?, here: String, hub: String?) -> Way {
        guard let agreed = before?.h else { return .both }
        if hub == agreed || (hub.map { before?.p?.contains($0) ?? false } ?? false) { return .ours }
        if here == agreed { return .hubs }
        return .both
    }
}

/// The content of each file this device and the Hub last agreed on, for a three-way merge (config/hub/lib/bases.py).
/// The Hub serves only the newest version, and a merge field by field needs the one both sides started from. Only used
/// while its hash is the manifest's, so a copy left behind by a crash is never taken for another version's base.
struct HubBases: Sendable {
    let dir: URL
    let wanted: @Sendable (String) -> Bool

    init(_ folder: HubFolder, _ collection: String, wanted: @escaping @Sendable (String) -> Bool) {
        dir = folder.state.appendingPathComponent("base/\(collection)", isDirectory: true)
        self.wanted = wanted
    }

    func get(_ path: String, hash: String?) -> Data? {
        guard let hash, wanted(path), let data = HubFolder.read(HubFolder.join(dir, path)) else { return nil }
        return HubFolder.hash(data) == hash ? data : nil
    }

    func put(_ path: String, _ data: Data) {
        if wanted(path) { try? HubFolder.write(HubFolder.join(dir, path), data) }
    }

    func drop(_ path: String) {
        HubFolder.remove(HubFolder.join(dir, path))
    }

    /// Keeps a copy of every file that is as last agreed and has none (or a stale one), so its first conflict can
    /// already be merged
    func fill(_ manifest: HubManifest, _ local: [String: String], read: (String) -> Data?) {
        for (path, h) in local where manifest.entry(path)?.h == h && wanted(path) && get(path, hash: h) == nil {
            if let data = read(path), HubFolder.hash(data) == h { put(path, data) }
        }
    }
}
