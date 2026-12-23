import Foundation

/// What one sync of one collection did, for the status
struct HubReport: Sendable, Equatable {
    var collection: String
    var fetched = 0, sent = 0, deletedHere = 0, deletedThere = 0
    var keptBoth: [String] = []         // paths whose two sides were both kept
    var merged: [String] = []           // merged into one
    var revived: [String] = []          // deleted elsewhere but edited here: brought back
    var adjusted: [String] = []         // changed by the rule after the fetch (afterPull), sent with the rest
    var renamed: [[String]] = []        // [old, new]: renamed on one side, the old name's edit or deletion followed it
    var skipped: [String: String] = [:] // path: why the Hub refused it
    var heldDeletes = 0                 // deletions held back by the guard
    var fresh = false
    var missing = false                 // the collection's folder is gone: nothing synced

    var changedHere: Int { fetched + deletedHere + keptBoth.count }
}

/// One sync of one collection: first what changed on the Hub, then what changed here. Nightdrive's
/// config/hub/lib/sync.py, rule for rule; read its docstring for the why. In short:
///
/// - Nothing is deleted because it is missing. A file here the Hub doesn't have is sent; one on the Hub that isn't
///   here is fetched, unless the manifest says this device had it and deleted it. Only a tombstone deletes here, and
///   only a file unchanged since the last agreement.
/// - A deletion never wins over an edit, unless the rule says its deletion wins (deletionWins: an Inbox message its
///   sender took back, #4914): then the edit goes, in either order, and the deletion is made on the edit's version.
/// - Both sides edited: the rule merges them from the agreed version (HubBases), or keeps both.
/// - A fresh start (the first sync, another Hub, a Hub put back) only adds and merges.
/// - A rename is a new file and a deletion (Notes: a note's file follows its title). When one side renamed a file and
///   the other edited it meanwhile, the rule may know the new name by its content (moved): the edit goes there instead
///   of bringing the old name back, and the old name goes.
/// - Many files gone here at once aren't sent as deletions unless asked.
///
/// A crash or a lost connection at any point is safe to sync again: a write the Hub already has answers
/// "changed: false", and a fetched file not yet in the manifest matches by hash next time.
actor HubSync {
    /// Deletions made here past this many, and past half the files, are held back (a guard, not a rule for daily use)
    static let deleteGuard = 20
    /// The manifest is saved page by page, and within a page after this many files (or `saveAfter` seconds): a first sync
    /// fetches a page of up to 1000 files, and the files written before an app that was stopped half way (iOS ends a
    /// suspended app as it likes) counted as changes made here until a sync went past them again (Nightdrive #4380)
    static let saveEvery = 50
    static let saveAfter: TimeInterval = 2

    let hub: HubClient
    let rule: any HubRule
    let folder: HubFolder
    let allowDeletes: Bool
    let progress: HubProgress?
    /// Bytes: a file over this goes in pieces (HubUpload), and the most a piece is; smaller in the tests
    let big: Int, piece: Int
    private var man: HubManifest
    private var unsaved = 0, savedAt = Date()
    private let bases: HubBases
    private(set) var report: HubReport
    private var pulled: [String] = []
    private var madeThere: [String] = []        // of those, the ones new to this device: where a rename elsewhere went
    private var madeHereNow: [String]?          // paths new here since the last sync: where a rename here went

    init(hub: HubClient, rule: any HubRule, folder: HubFolder, allowDeletes: Bool = false, progress: HubProgress? = nil,
         big: Int = HubUpload.big, piece: Int = HubUpload.piece) {
        self.hub = hub
        self.big = big
        self.piece = piece
        self.rule = rule
        self.folder = folder
        self.allowDeletes = allowDeletes
        self.progress = progress
        man = HubManifest.load(folder, rule.name)
        bases = HubBases(folder, rule.name, wanted: { [rule] in rule.keepsBase($0) })
        report = HubReport(collection: rule.name)
    }

    private var name: String { rule.name }

    // MARK: Files here

    private func url(_ path: String) -> URL { folder.file(name, path) }
    private func localHash(_ path: String) -> String? { HubFolder.hash(of: url(path)) }
    private func read(_ path: String) -> Data? { HubFolder.read(url(path)) }

    /// Writes the Hub's content over the file here, only while it is still as `expect` (its hash, nil for none): an
    /// edit made since the decision is kept as the other side instead
    private func write(_ path: String, _ data: Data, expect: String?) throws {
        // The look and the write as one: the app's own write (HubEngine.write) looks first too (#4780)
        HubFolder.changing.lock()
        defer { HubFolder.changing.unlock() }
        var data = data
        if let now = localHash(path), now != expect, now != HubFolder.hash(data), let mine = read(path) {
            data = try settle(path, mine: mine, theirs: data).content
        }
        try HubFolder.write(url(path), data)
        report.fetched += 1
    }

    /// Both sides changed path since they last agreed: (content to put in place, copy's path or nil). Merged when the
    /// rule can, from the agreed version; else the rule keeps this side and the Hub's goes in place.
    private func settle(_ path: String, mine: Data, theirs: Data) throws -> (content: Data, copy: String?) {
        let m = man.entry(path)
        let base = bases.get(path, hash: m != nil ? m?.h : man.ancestor(path))
        if let merged = base.map({ rule.merge(path, base: $0, mine: mine, theirs: theirs) })
            ?? rule.mergeWithoutBase(path, mine: mine, theirs: theirs) {
            if !report.merged.contains(path) { report.merged.append(path) }
            return (merged, nil)
        }
        report.keptBoth.append(path)
        return (theirs, try rule.keepBoth(path, mine, in: folder))
    }

    // MARK: Renames

    /// Paths new here since the last agreement (made, or renamed to): read once a sync, before the push agrees on them
    private func madeHere() -> [String] {
        if let madeHereNow { return madeHereNow }
        let made = HubFolder.scan(folder.files(name), accept: rule.accept, hashes: HubHashes(folder, name)).keys.filter { man.entry($0)?.h == nil }.sorted()
        madeHereNow = made
        return made
    }

    /// path was renamed on one side (to one of candidates) and edited on the other (`edit`): the edit goes into the new
    /// name when the rule knows it and it wasn't edited there too. Returns the new name, or nil
    private func follow(_ path: String, _ m: HubManifest.Entry?, edit: Data, candidates: [String]) -> String? {
        guard let h = m?.h, let old = bases.get(path, hash: h),
              let to = rule.moved(path, old: old, candidates: candidates, in: folder),
              rule.carry(path, to: to, edit: edit, old: old, in: folder) else { return nil }
        report.renamed.append([path, to])
        return to
    }

    /// The manifest's agreement on path, its content kept as a later merge's base (hash nil: deleted)
    private func agreed(_ path: String, _ version: Int, _ hash: String?, _ data: Data? = nil) {
        man.set(path, version: version, hash: hash)
        if hash == nil {
            bases.drop(path)
        } else if let data {
            bases.put(path, data)
        }
    }

    // MARK: From the Hub

    /// `estimate`: how many changes a first (or fresh) pull is likely to find, the Hub's count of live files, so the
    /// progress's total is about right from the first page on rather than growing by a page at a time
    private func pull(estimate: Int) async throws {
        var seen = 0, planned = 0
        while true {
            let page = try await hub.changes(name, since: man.cursor)
            seen += page.changes.count
            let want = page.more == true ? max(seen, estimate) : seen
            progress?.plan(want - planned)
            planned = want
            for c in page.changes {
                try await pullOne(c)
                progress?.step()
                saveNowAndThen()
            }
            man.cursor = page.cursor
            try save()      // page by page: a long first sync that breaks off goes on from here
            if page.more != true { return }
        }
    }

    private func save() throws {
        try man.save(folder, name)
        unsaved = 0
        savedAt = Date()
    }

    /// Within a page: the entries agreed so far without moving the cursor (safe at any point, as a file whose entry is
    /// already at the change's version is skipped when the page comes again), so what was fetched isn't counted as a
    /// change made here should the app be stopped before the page's end
    private func saveNowAndThen() {
        unsaved += 1
        if unsaved >= Self.saveEvery || Date().timeIntervalSince(savedAt) >= Self.saveAfter { try? save() }
    }

    private func pullOne(_ c: HubChange) async throws {
        let path = c.path, m = man.entry(path)
        // A name the Hub wouldn't take from us (`..`, an absolute path) never comes from it either: it could write
        // outside the collection's folder (#4780)
        guard HubNames.isPath(path), rule.accept(path) else { return }
        if let m, m.v >= c.version { return }       // this device's own write coming back
        let here = localHash(path)
        if c.deleted {
            if here != nil, let mine = read(path) {
                if let m, m.h == here {
                    if let to = rule.moved(path, old: mine, candidates: madeThere, in: folder) {
                        // Renamed on another device, unchanged here: it is in its new name already
                        try rule.movedAway(path, to: to, in: folder)
                        report.renamed.append([path, to])
                    } else {
                        try rule.putAway(path, in: folder)
                        report.deletedHere += 1
                    }
                } else if m?.h != nil, rule.deletionWins(path) {
                    // Edited here, deleted on another device: the deletion wins all the same
                    try rule.putAway(path, in: folder)
                    report.deletedHere += 1
                } else if let to = follow(path, m, edit: mine, candidates: madeThere) {
                    // Renamed on another device, edited here: the edit is in the new name, which the push sends
                    try rule.movedAway(path, to: to, in: folder)
                } else {
                    // Edited here (or never agreed on): the edit wins. Recorded as the tombstone with no content, so
                    // the push sees a difference and writes it back with the tombstone's version as base.
                    report.revived.append(path)
                }
            }
            agreed(path, c.version, nil)
            return
        }
        if here == c.hash {
            man.set(path, version: c.version, hash: here)       // its base is kept by bases.fill, in the push
            return
        }
        var way: HubFresh.Way?
        if let here, m == nil {
            // No agreement with this Hub (a fresh start): which side is newer, if the entry from before can tell
            way = HubFresh.choose(before: man.before?[path], here: here, hub: c.hash)
            if way == .ours {
                // The Hub's copy is old: agreed at its version, so the push sends this device's with it as base
                man.set(path, version: c.version, hash: c.hash)
                return
            }
        }
        if here == nil, m == nil, rule.deletionWins(path), wentWith(path) {
            // New from another device inside what was deleted here (a file an update added to a message taken back
            // here): never fetched; agreed at the Hub's version, so the push deletes it there too
            man.set(path, version: c.version, hash: c.hash)
            return
        }
        let st = try await hub.get(name, path)
        if st.deleted || st.version == 0 { return }     // deleted since the list was made: a later page has it
        // Another content at the listed version was agreed as it and pushed back as this device's edit (#5622)
        _ = try checkedListed(c, st)
        if here == nil, m?.h != nil, rule.deletionWins(path) {
            // Deleted here, edited on another device: the deletion wins, made by the push on the edit's version
            agreed(path, st.version, st.hash, st.body)
            return
        }
        if here == nil, m?.h != nil, follow(path, m, edit: st.body, candidates: madeHere()) != nil {
            // Renamed here, edited on another device: the edit is in the new name; agreed at the Hub's version, the
            // old name's deletion goes with the push
            agreed(path, st.version, st.hash, st.body)
            return
        }
        var data = st.body
        if rule.refuses(path, data) {
            // Not agreed either: this device's next edit goes over it, merged with nothing of it
            report.skipped[path] = "unreadable"
            return
        }
        if here != nil, !(m != nil && m?.h == here), way != .hubs, let mine = read(path) {
            // Both sides changed (or a fresh start found two different files): merged, or the Hub's in place and ours
            // kept. A merge differs from the Hub's, so the push sends it in this same sync.
            data = try settle(path, mine: mine, theirs: st.body).content
        }
        try write(path, data, expect: here)
        agreed(path, st.version, st.hash, st.body)
        pulled.append(path)
        if here == nil && m == nil { madeThere.append(path) }
    }

    /// Puts path away held with the app's own writes (HubEngine.write), so a mark made on the page meanwhile isn't
    /// written into a folder half gone
    private func putAwayHeld(_ path: String) throws {
        HubFolder.changing.lock()
        defer { HubFolder.changing.unlock() }
        try rule.putAway(path, in: folder)
    }

    /// Whether what path goes with (HubRule.goesWith) was here and is deleted here
    private func wentWith(_ path: String) -> Bool {
        guard let whole = rule.goesWith(path) else { return false }
        return man.entry(whole) != nil && localHash(whole) == nil
    }

    // MARK: To the Hub

    private func push() async throws {
        let local = HubFolder.scan(folder.files(name), accept: rule.accept, hashes: HubHashes(folder, name))
        if madeHereNow == nil { madeHereNow = local.keys.filter { man.entry($0)?.h == nil }.sorted() }
        bases.fill(man, local) { read($0) }
        let (changed, gone) = man.pending(local)
        let many = gone.count > Self.deleteGuard && gone.count * 2 > man.live.count
        progress?.plan(changed.count + (many && !allowDeletes ? 0 : gone.count))
        for path in changed {
            defer { progress?.step() }
            guard let h = local[path] else { continue }
            for copy in try await pushOne(path, h) {
                // The other side of a conflict, kept as a file of its own in the collection: send it too
                if let ch = localHash(copy) { _ = try await pushOne(copy, ch) }
            }
        }
        if many && !allowDeletes {
            report.heldDeletes = gone.count
            return
        }
        for path in gone {
            try await deleteOne(path)
            progress?.step()
        }
    }

    /// Sends one file; returns the paths of any copies a conflict made in the collection
    private func pushOne(_ path: String, _ hash: String) async throws -> [String] {
        let m = man.entry(path)
        var base = m?.v ?? 0, h = hash
        guard HubNames.isPath(path) else {
            report.skipped[path] = "bad_name"
            return []
        }
        if let size = fileSize(path), size > big && hub.chunk != nil || size > HubUpload.wholeMax {
            try await pushBig(path, h, size: size)
            return []
        }
        guard var data = read(path), HubFolder.hash(data) == h else { return [] }   // changed since the scan
        if rule.refuses(path, data) {
            report.skipped[path] = "unreadable"     // sent once mended; the other devices keep theirs
            return []
        }
        var copies: [String] = []
        for _ in 0..<3 {
            do {
                let r = try await hub.put(name, path, data, base: base, hash: h)
                agreed(path, r.version, h, data)
                if r.changed ?? true { report.sent += 1 }
                return copies
            } catch HubProblem.conflict(let st) {
                if st.deleted, m?.h != nil, rule.deletionWins(path) {
                    // Deleted on another device since the pull, and the deletion wins over this edit
                    try putAwayHeld(path)
                    agreed(path, st.version, nil)
                    report.deletedHere += 1
                    return copies
                }
                if st.deleted || st.version == 0 {
                    // Deleted on the Hub (or a new Hub): the edit wins over the deletion
                    if m?.h != nil && st.deleted { report.revived.append(path) }
                    base = st.version
                    continue
                }
                let (merged, copy) = try settle(path, mine: data, theirs: st.body)
                try write(path, merged, expect: h)
                agreed(path, st.version, st.hash, st.body)
                if let copy { copies.append(copy) }
                if copy != nil || merged == st.body { return copies }
                // Merged: sent on the Hub's version, as the file is now (write may have merged an edit meanwhile)
                guard let now = read(path) else { return copies }
                data = now
                h = HubFolder.hash(now)
                base = st.version
                if h == st.hash { return copies }
            } catch HubProblem.hub(status: let status, code: let code, message: _) where status == 400 || status == 413 {
                // A name the Hub refuses, a path that clashes, a file too large: kept here, said in the status
                report.skipped[path] = code
                return copies
            }
        }
        return copies
    }

    private func fileSize(_ path: String) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url(path).path)[.size] as? NSNumber)?.intValue
    }

    /// Sends one big file in pieces (HubUpload), as Nightdrive's sync_big.py push_big: never merged (a recording
    /// doesn't change once made), and never held in memory. A deletion on the Hub doesn't win over it. When the Hub
    /// has another file of the name, this one stays here, said in the status (`conflict`): the only big files here are
    /// this device's own recordings, under names of their own (RecorderInRule), so it isn't worth fetching the Hub's
    /// hundreds of MB to keep both.
    private func pushBig(_ path: String, _ hash: String, size: Int) async throws {
        guard hub.chunk != nil else {
            report.skipped[path] = "too_large"      // a Hub from before uploads: it waits until the Hub is updated
            return
        }
        let m = man.entry(path)
        var base = m?.v ?? 0
        for _ in 0..<3 {
            do {
                let r = try await HubUpload.send(hub, name, path, file: url(path), size: size, base: base, hash: hash,
                                                 piece: piece)
                agreed(path, r.version, hash)
                if r.changed ?? true { report.sent += 1 }
                return
            } catch is HubUpload.Changed {
                return      // changed while it was sent: the next sync sends it as it is then
            } catch HubProblem.conflict(let st) {
                if st.deleted || st.version == 0 || st.damaged {
                    // Deleted on the Hub (or a new Hub, or its content lost there): this one goes on its version
                    if m?.h != nil && st.deleted { report.revived.append(path) }
                    base = st.version
                    continue
                }
                if st.hash == hash {
                    agreed(path, st.version, hash)
                    return
                }
                report.skipped[path] = "conflict"
                return
            } catch HubProblem.hub(status: let status, code: let code, message: _) where status == 400 || status == 413 {
                report.skipped[path] = code
                return
            }
        }
    }

    private func deleteOne(_ path: String) async throws {
        guard let m = man.entry(path) else { return }
        do {
            guard let r = try await hub.delete(name, path, base: m.v) else {
                man.drop(path)
                bases.drop(path)
                return
            }
            agreed(path, r.version, nil)
            if r.changed ?? true { report.deletedThere += 1 }
        } catch HubProblem.conflict(let st) {
            if st.deleted {
                agreed(path, st.version, nil)
            } else if st.version == 0 {
                man.drop(path)
                bases.drop(path)
            } else if rule.deletionWins(path) || rule.refuses(path, st.body) {
                // Edited on another device since the pull, and this deletion wins (or it isn't a file the app takes): made again on the edit's version
                agreed(path, st.version, st.hash, st.body)
                try await deleteOne(path)
            } else if let to = follow(path, m, edit: st.body, candidates: madeHere()) {
                // Renamed here, edited on another device since the pull: the edit is in the new name, sent again, and
                // the old name's deletion made on the edit's version
                agreed(path, st.version, st.hash, st.body)
                if let h = localHash(to) { _ = try await pushOne(to, h) }
                try await deleteOne(path)
            } else {
                // Edited on another device since: the edit wins, it comes back here
                try write(path, st.body, expect: nil)
                agreed(path, st.version, st.hash, st.body)
                report.revived.append(path)
            }
        }
    }

    // MARK: One sync

    /// `newest` is the Hub's newest version in the collection: one older than a version this device has seen means
    /// the Hub went back (put back from a copy), and it starts fresh
    /// `files`: the Hub's count of the collection's live files, for the progress of a first or fresh sync
    func run(server: String, newest: Int?, files: Int? = nil) async throws -> HubReport {
        report.fresh = man.start(server: server, newest: newest)
        let estimate = man.cursor == 0 ? files ?? 0 : 0
        let live = man.live.isEmpty ? (man.before ?? [:]).compactMapValues(\.h) : man.live
        if !live.isEmpty && !FileManager.default.fileExists(atPath: folder.files(name).path) {
            // The copy's folder is gone while this device has synced files in it: its deletions aren't sent and
            // nothing is fetched, which would turn the rest into deletions next time
            report.missing = true
            report.heldDeletes = live.count
            return report
        }
        do {
            try await pull(estimate: estimate)
            if !pulled.isEmpty { report.adjusted = rule.afterPull(pulled, in: folder) }
            try await push()
            man.finish()
        } catch {
            try? man.save(folder, name)
            throw error
        }
        try man.save(folder, name)
        return report
    }

    /// The changes made here that wait for the Hub, counted without it, for the status (HubManifest.waiting)
    static func pending(_ rule: any HubRule, in folder: HubFolder) -> Int {
        let man = HubManifest.load(folder, rule.name)
        return man.waiting(HubFolder.scan(folder.files(rule.name), accept: rule.accept,
                                          hashes: HubHashes(folder, rule.name)))
    }
}
