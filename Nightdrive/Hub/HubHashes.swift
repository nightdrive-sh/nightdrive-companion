import Foundation

/// Hashes of a collection's big files as last scanned, by their size, times and inode (ROOT/state/hashes/), as
/// Nightdrive's config/hub/lib/manifest.py Hashes keeps them on the computer (#3400 there). Every write of the app's
/// counts the changes waiting with a scan of every collection, and a sync scans each too: hashing the copy whole each
/// time, Tasks' attachments and the Inbox's pictures (two gigabytes on a phone), held a new task's Add for seconds
/// (Nightdrive #5387). A small file is hashed every time, which costs little and can't be fooled. The stat is taken
/// before the read, so a file written meanwhile differs from its entry next time and is hashed again; any write
/// changes the file's ctime, and the copy's atomic writes its inode too.
/// The computer keeps files of 1 MiB and up; here 64 KiB and up, as most of a phone's copy is pictures under 1 MiB
/// (the Inbox's 200–900 KB): at 1 MiB a scan still read 1.2 GB, at 64 KiB some 40 MB.
final class HubHashes {
    static let cached: Int64 = 1 << 16      // bytes: a file this big or bigger has its hash kept by its stat

    struct Entry: Codable, Equatable {
        let key: [Int64]                    // size, modified and changed (ns), inode
        let h: String
    }

    private let url: URL
    private let old: [String: Entry]
    private var new: [String: Entry] = [:]

    init(_ folder: HubFolder, _ collection: String) {
        url = folder.state.appendingPathComponent("hashes/\(collection).json")
        old = HubFolder.read(url).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    /// The file's stat as an entry's key, or nil when it is gone
    static func key(_ file: URL) -> [Int64]? {
        var st = stat()
        guard stat(file.path, &st) == 0 else { return nil }
        let ns = { (t: timespec) in Int64(t.tv_sec) * 1_000_000_000 + Int64(t.tv_nsec) }
        return [Int64(st.st_size), ns(st.st_mtimespec), ns(st.st_ctimespec), Int64(bitPattern: UInt64(st.st_ino))]
    }

    /// The hash of `file` (its path in the collection `path`), from the last scan when its stat is as it was then
    func hash(_ path: String, _ file: URL) -> String? {
        guard let key = Self.key(file) else { return nil }
        if key[0] < Self.cached { return HubFolder.hash(of: file) }
        let h = old[path].flatMap { $0.key == key ? $0.h : nil } ?? HubFolder.hash(of: file)
        if let h { new[path] = Entry(key: key, h: h) }
        return h
    }

    /// Kept for the next scan: the big files this one saw, so a file gone leaves no entry behind
    func save() {
        guard new != old, let data = try? JSONEncoder().encode(new) else { return }
        try? HubFolder.write(url, data)
    }
}
