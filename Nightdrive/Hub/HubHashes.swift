import Foundation

/// Hashes of a collection's big files as last scanned, by their stat (ROOT/state/hashes/), as Nightdrive's
/// config/hub/lib/manifest.py Hashes keeps them on the computer (#3400 there). Every write of the app's
/// counts the changes waiting with a scan of every collection, and a sync scans each too: hashing the copy whole each
/// time, Tasks' attachments and the Inbox's pictures (two gigabytes on a phone), held a new task's Add for seconds
/// (Nightdrive #5387). A small file is hashed every time, which costs little and can't be fooled. The stat is taken
/// before the read, so a file written meanwhile differs from its entry next time and is hashed again.
/// The stat is the size, the modification time, the inode (the copy's atomic writes change it) and APFS's count of
/// the writes to the content, which tells a file written in place with its time put back. Not the ctime, as on the
/// computer: iOS touches every file of the app's container when it installs an update (seen on an iPhone: 5387 files'
/// ctimes within 2 s, all else as it was), so each update's first opening read the whole copy, gigabytes (#6046).
/// Kept as the scan goes on too (`saveEvery`), so an app ended midway doesn't start the reading over.
/// The computer keeps files of 1 MiB and up; here 64 KiB and up, as most of a phone's copy is pictures under 1 MiB
/// (the Inbox's 200–900 KB): at 1 MiB a scan still read 1.2 GB, at 64 KiB some 40 MB.
final class HubHashes {
    static let cached: Int64 = 1 << 16      // bytes: a file this big or bigger has its hash kept by its stat

    static let saveEvery: Int64 = 1 << 26   // bytes read: how much an app ended mid-scan reads again at most

    struct Entry: Codable, Equatable {
        let key: [Int64]                    // Self.key
        let h: String
    }

    private let url: URL
    private let old: [String: Entry]
    private var new: [String: Entry] = [:]
    private var unsaved: Int64 = 0          // bytes read since the last save
    private let saveEvery: Int64

    init(_ folder: HubFolder, _ collection: String, saveEvery: Int64 = HubHashes.saveEvery) {
        self.saveEvery = saveEvery
        url = folder.state.appendingPathComponent("hashes/\(collection).json")
        old = HubFolder.read(url).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    /// The file's stat as an entry's key, or nil when it is gone: size, modified (ns), inode, writes, and the ctime
    /// (ns) only on a volume that doesn't count writes (0 where it does)
    static func key(_ file: URL) -> [Int64]? {
        var st = stat()
        guard stat(file.path, &st) == 0 else { return nil }
        let ns = { (t: timespec) in Int64(t.tv_sec) * 1_000_000_000 + Int64(t.tv_nsec) }
        let writes = writes(file)
        return [Int64(st.st_size), ns(st.st_mtimespec), Int64(bitPattern: UInt64(st.st_ino)), writes,
                writes == 0 ? ns(st.st_ctimespec) : 0]
    }

    /// The volume's count of writes to the file's content (getattrlist(2), ATTR_CMN_GEN_COUNT: the same count is the
    /// same data, and attributes or permissions changed don't count), or 0 when it has none
    static func writes(_ file: URL) -> Int64 {
        var ask = attrlist()
        ask.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        ask.commonattr = attrgroup_t(ATTR_CMN_GEN_COUNT)
        var got: (length: UInt32, count: UInt32) = (0, 0)
        let size = MemoryLayout.size(ofValue: got)
        guard getattrlist(file.path, &ask, &got, size, UInt32(FSOPT_ATTR_CMN_EXTENDED)) == 0,
              got.length == UInt32(size) else { return 0 }
        return Int64(got.count)
    }

    /// The hash of `file` (its path in the collection `path`), from the last scan when its stat is as it was then
    func hash(_ path: String, _ file: URL) -> String? {
        guard let key = Self.key(file) else { return nil }
        if key[0] < Self.cached { return HubFolder.hash(of: file) }
        if let e = old[path], e.key == key {
            new[path] = e
            return e.h
        }
        guard let h = HubFolder.hash(of: file) else { return nil }
        new[path] = Entry(key: key, h: h)
        unsaved += key[0]
        if unsaved >= saveEvery {
            // With the last scan's of the files not come to yet: they are as good as they were
            write(old.merging(new) { $1 })
            unsaved = 0
        }
        return h
    }

    /// Kept for the next scan: the big files this one saw, so a file gone leaves no entry behind
    func save() {
        if new != old { write(new) }
    }

    private func write(_ entries: [String: Entry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? HubFolder.write(url, data)
    }
}
