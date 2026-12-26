import CryptoKit
import Foundation

/// Where the app keeps its copy of the Hub's collections, and the sync's own state beside it:
///
/// ```
/// ROOT/files/<collection>/<path>       the copy: what the app reads and writes (Tasks' list/task.ics)
/// ROOT/state/<collection>.json         the manifest: what this device last agreed with the Hub on (HubManifest)
/// ROOT/state/base/<collection>/<path>  the agreed content of files the app merges (HubBases)
/// ROOT/state/hashes/<collection>.json  the big files' hashes as last scanned, by their stat (HubHashes)
/// ROOT/kept/conflicts|trash/<collection>/<path>   a side that lost a conflict, a file deleted elsewhere: never lost
/// ```
///
/// ROOT is Application Support/Hub in the app, a temporary folder in the tests. Everything is plain files, as on the
/// computer (Nightdrive's config/hub), so the same rules hold: a change made here is a file that differs from the
/// manifest, and waits there until the Hub answers (the queue of outgoing changes is the copy itself).
struct HubFolder: Sendable {
    let root: URL
    /// This device's kind, for a kept copy's name ("iPad"): which device's version it is
    let device: String

    init(root: URL, device: String) {
        self.root = root
        self.device = device
    }

    static func appDefault(device: String) -> HubFolder {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return HubFolder(root: support.appendingPathComponent("Hub", isDirectory: true), device: device)
    }

    func files(_ collection: String) -> URL { root.appendingPathComponent("files/\(collection)", isDirectory: true) }
    var state: URL { root.appendingPathComponent("state", isDirectory: true) }
    func kept(_ kind: String, _ collection: String) -> URL {
        root.appendingPathComponent("kept/\(kind)/\(collection)", isDirectory: true)
    }

    func file(_ collection: String, _ path: String) -> URL {
        Self.join(files(collection), path)
    }

    static func join(_ dir: URL, _ path: String) -> URL {
        path.split(separator: "/").reduce(dir) { $0.appendingPathComponent(String($1)) }
    }

    // MARK: Files

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The file's content, or nil when there is none (or it is a folder)
    static func read(_ url: URL) -> Data? {
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &dir), !dir.boolValue else { return nil }
        return try? Data(contentsOf: url)
    }

    /// The file's hash, read a piece at a time: a recording is hundreds of MB, never held whole (#5516). Each piece in a
    /// pool of its own: FileHandle hands it autoreleased, so without one every piece stayed in memory until the whole
    /// scan was over, and a scan of a phone's gigabytes of pictures was the app's end at iOS's limit (#6043)
    static func hash(of url: URL) -> String? {
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &dir), !dir.boolValue,
              let f = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? f.close() }
        var sha = SHA256()
        do {
            while try autoreleasepool(invoking: {
                guard let piece = try f.read(upToCount: 1 << 20), !piece.isEmpty else { return false }
                sha.update(data: piece)
                return true
            }) {}
        } catch {
            return nil
        }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Held while a file of the copy is looked at and then written: the sync's write of the Hub's content (HubSync)
    /// and the app's write of its own change (HubEngine.write with a base) each check what the file is first, and the
    /// two run on actors of their own, so neither writes over what the other wrote between its look and its write
    static let changing = NSLock()

    /// Writes whole or not at all: the app (or the web view) reading the copy never sees half a file
    static func write(_ url: URL, _ data: Data) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// `url` itself, or with .2, .3 … before its suffix when that name is taken: a kept file never replaces another
    static func free(_ url: URL) -> URL {
        guard FileManager.default.fileExists(atPath: url.path) else { return url }
        let ext = url.pathExtension, stem = url.deletingPathExtension()
        var n = 2
        while true {
            var u = stem.deletingLastPathComponent().appendingPathComponent("\(stem.lastPathComponent).\(n)")
            if !ext.isEmpty { u.appendPathExtension(ext) }
            if !FileManager.default.fileExists(atPath: u.path) { return u }
            n += 1
        }
    }

    /// Folders `path`'s file was in that are empty now go too (a list deleted elsewhere); the collection's own stays
    static func tidy(_ dir: URL, _ path: String) {
        var parts = path.split(separator: "/").dropLast()
        while !parts.isEmpty {
            let d = join(dir, parts.joined(separator: "/"))
            guard (try? FileManager.default.contentsOfDirectory(atPath: d.path))?.isEmpty == true else { return }
            try? FileManager.default.removeItem(at: d)
            parts = parts.dropLast()
        }
    }

    /// [path: hash] of the files under `dir` that `accept` takes. Hidden files and folders are left out (a half-written
    /// temporary, `.DS_Store`: the Hub refuses such names anyway), and links too: a link would send what it points to.
    /// Names are given in NFC, the Hub's form (HubNames.normalized).
    /// With `hashes`, a big file's hash comes from the last scan while its stat is the same (HubHashes), and the scan's
    /// are kept for the next.
    static func scan(_ dir: URL, accept: (String) -> Bool, hashes: HubHashes? = nil) -> [String: String] {
        var out: [String: String] = [:]
        let fm = FileManager.default
        func walk(_ url: URL, _ rel: String) {
            guard let names = try? fm.contentsOfDirectory(atPath: url.path) else { return }
            // A pool for each: thousands of files' attributes in one run with no pause (#6043)
            for raw in names.sorted() where !raw.hasPrefix(".") { autoreleasepool {
                let name = HubNames.normalized(raw)
                let child = url.appendingPathComponent(raw)
                let path = rel.isEmpty ? name : rel + "/" + name
                guard let attrs = try? fm.attributesOfItem(atPath: child.path),
                      let type = attrs[.type] as? FileAttributeType else { return }
                if type == .typeDirectory {
                    walk(child, path)
                } else if type == .typeRegular, accept(path), let h = hashes?.hash(path, child) ?? hash(of: child) {
                    out[path] = h       // gone between the listing and the read: the next sync sees it
                }
            } }
        }
        walk(dir, "")
        hashes?.save()
        return out
    }
}
