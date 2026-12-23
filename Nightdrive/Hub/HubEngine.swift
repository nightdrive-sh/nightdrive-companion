import Foundation

/// How the app's Hub sync stands, for its settings and (later) the views that read the copy
struct HubStatus: Sendable, Equatable {
    enum Reach: Sendable, Equatable { case unknown, reachable, unreachable, noHub }
    var reach: Reach = .unknown
    var lastSync: Date?
    var problem: String?            // the last sync's error, when it had one
    var pending = 0                 // changes made here that wait for the Hub (the outgoing queue)
    var server: String?
    var reports: [HubReport] = []   // the last sync's, one a collection
    var syncing = false             // a sync runs now
    var done = 0, total = 0         // how far it is (HubProgress): files looked at of those found so far
    /// The collection a running sync is at now (nil between syncs): the page holds what it shows of that one until
    /// its pull is through, rather than drawing each file as it comes (TasksAPI.sync, Nightdrive #5239)
    var collection: String?
}

/// The app's Hub sync, independent of any view: one at a time, from the copy in `folder` to the Hub at `url` and back
/// (HubSync per collection), and the live loop while the app is open (Nightdrive's config/hub/lib/live.py):
///
/// - A change made in the app goes into the copy (write, remove) and asks for a sync at once. Without the Hub it waits
///   there: the copy is the queue, as on the computer, and the first answer from the Hub sends it.
/// - Changes from elsewhere: one waiting changes request a collection (protocol.md › Changes, wait), held up to
///   `wait` seconds; an answer with another device's change is a sync.
/// - A Hub out of reach is tried again after `retry` seconds, longer each time.
///
/// In the background the app gets a sync now and then from iOS (BGAppRefreshTask, HubService), with `sync()`.
actor HubEngine {
    static let wait = 50                                        // the Hub's most is 55
    static let retry: [UInt64] = [2, 5, 15, 30, 60]             // seconds
    /// How often a running sync's progress goes to the status
    static let progressEvery: UInt64 = 300_000_000              // nanoseconds

    let folder: HubFolder
    let rules: [any HubRule]
    private(set) var url: URL?
    private(set) var status = HubStatus()
    private let publish: @Sendable (HubStatus) -> Void
    private let session = HubClient.makeSession()
    private let timeout: TimeInterval
    /// The tests' handle on a sync half way, given each sync's steps done so far (HubProgress)
    private let observe: (@Sendable (Int) -> Void)?

    private var running: Task<HubStatus, Never>?
    private var again = false
    /// The one collection the running sync is of (sync(only:)); nil: all of them
    private var scope: String?
    private var idle: Task<Bool, Never>?        // the live loop's wait or pause, which a change here cuts short

    init(folder: HubFolder, rules: [any HubRule], url: URL?, timeout: TimeInterval = HubClient.timeout,
         observe: (@Sendable (Int) -> Void)? = nil, publish: @escaping @Sendable (HubStatus) -> Void) {
        self.folder = folder
        self.rules = rules
        self.url = url
        self.timeout = timeout
        self.observe = observe
        self.publish = publish
        status.reach = url == nil ? .noHub : .unknown
    }

    func setURL(_ url: URL?) {
        guard url != self.url else { return }
        // Another Hub is another server id: each collection's manifest starts fresh with it (HubManifest.start)
        self.url = url
        // The count as it was until the recount answers: counted here, on the app's start, it held the first writes
        status = HubStatus(reach: url == nil ? .noHub : .unknown, pending: status.pending)
        status.syncing = running != nil
        publish(status)
        changedHere()
    }

    // MARK: The copy

    func file(_ collection: String, _ path: String) -> URL {
        folder.file(collection, path)
    }

    /// Writes a file of the copy and sends it as soon as the Hub answers. `base`: the file as the change was made
    /// from it, when it was read first (a task edited). Should a sync have brought another device's version since, the
    /// change is merged into that by the collection's rule, as the sync merges, or refused (409 changed) when it can't
    /// be: written over it, the other device's change would be lost, as the sync takes the copy for this device's
    /// edit of what it just agreed on (#4780).
    func write(_ collection: String, _ path: String, _ data: Data, base: Data? = nil) throws {
        guard HubNames.isPath(path),
              let rule = rules.first(where: { $0.name == collection && $0.accept(path) }) else {
            throw HubProblem.hub(status: 400, code: "bad_name", message: "Not a name the Hub takes: \(path)")
        }
        let url = folder.file(collection, path)
        HubFolder.changing.lock()
        defer { HubFolder.changing.unlock() }
        var data = data
        if let base, let now = HubFolder.read(url), now != base {
            guard let merged = rule.merge(path, base: base, mine: data, theirs: now) else {
                throw HubProblem.hub(status: 409, code: "changed",
                                     message: "It changed elsewhere meanwhile and couldn't be merged: try again.")
            }
            data = merged
        }
        try HubFolder.write(url, data)
        changedHere()
    }

    /// Removes a file of the copy: a deletion, sent as one (a file missing on the Hub never deletes, but one this
    /// device had and removed does)
    func remove(_ collection: String, _ path: String) {
        HubFolder.remove(folder.file(collection, path))
        HubFolder.tidy(folder.files(collection), path)
        changedHere()
    }

    /// A change written (or another Hub): the sync is woken at once, and the count of what waits follows once it is
    /// made, off the actor. Counted here it held every write (a new task's Add on the page) behind a scan of every collection
    /// (Nightdrive #5387); several writes in a row are counted once more after the one under way.
    private func changedHere() {
        kick()
        if recounting {
            recountAgain = true
            return
        }
        recounting = true
        Task { await self.recount() }
    }

    private var recounting = false
    private var recountAgain = false

    private func recount() async {
        repeat {
            recountAgain = false
            if let n = await countPending() {
                status.pending = n
                publish(status)
            }
        } while recountAgain
        recounting = false
    }

    func pendingCount() -> Int {
        rules.reduce(0) { $0 + HubSync.pending($1, in: folder) }
    }

    private var counts = 0          // counts started, so one that ends after a later one is dropped
    private var countShown = 0      // the count whose answer the status has

    /// pendingCount off the actor, so a write meanwhile doesn't wait for its scan; nil when a count started after it
    /// has answered already (it would put an older number back)
    private func countPending() async -> Int? {
        counts += 1
        let mine = counts
        let folder = folder, rules = rules
        let n = await Task.detached { rules.reduce(0) { $0 + HubSync.pending($1, in: folder) } }.value
        guard mine > countShown else { return nil }
        countShown = mine
        return n
    }

    // MARK: Syncing

    /// One sync of every collection; a call while one runs makes it run once more and waits for that
    @discardableResult
    func sync() async -> HubStatus {
        if let running {
            again = true
            return await running.value
        }
        let t = Task { await self.syncLoop() }
        running = t
        return await t.value
    }

    /// One sync of one collection: Podcasts', as an episode plays with the screen locked, where looking through every
    /// other collection each half minute would only use the battery. While another sync runs, that one runs once more
    @discardableResult
    func sync(only collection: String) async -> HubStatus {
        if running == nil { scope = collection }
        return await sync()
    }

    private func syncLoop() async -> HubStatus {
        repeat {
            again = false
            interrupted = nil
            await syncOnce()
            scope = nil         // once more is of everything: who asked meanwhile may have changed any of them
        } while again && !Task.isCancelled
        running = nil
        return status
    }

    private func syncOnce() async {
        guard let url else {
            status = HubStatus(reach: .noHub, pending: status.pending)
            publish(status)
            if let n = await countPending() {
                status.pending = n
                publish(status)
            }
            return
        }
        var client = HubClient(base: url, session: session, timeout: timeout)
        var reports: [HubReport] = []
        // Said at once, and how far it is a few times a second: a first sync of thousands of files takes minutes
        let progress = HubProgress(observe: observe)
        status.syncing = true
        status.done = 0
        status.total = 0
        publish(status)
        let ticker = Task { await self.tick(progress) }
        defer { ticker.cancel() }
        do {
            let info = try await client.info()
            client.server = info.server
            client.chunk = info.uploads?.chunk
            let list = try await client.collectionList()
            let newest = Dictionary(list.map { ($0.name, $0.version) }, uniquingKeysWith: max)
            let files = Dictionary(list.compactMap { c in c.files.map { (c.name, $0) } }, uniquingKeysWith: max)
            for rule in rules where scope == nil || scope == rule.name {
                status.collection = rule.name
                publish(status)
                let s = HubSync(hub: client, rule: rule, folder: folder, progress: progress)
                reports.append(try await s.run(server: info.server ?? "", newest: newest[rule.name],
                                               files: files[rule.name]))
            }
            status.reach = .reachable
            status.server = info.server
            status.lastSync = Date()
            status.problem = nil
            status.reports = reports
        } catch HubProblem.offline(let why) {
            status.reach = .unreachable
            status.problem = why
        } catch is CancellationError {
            // The network went or changed mid-sync (networkChanged): out of reach until the next try says otherwise.
            // Else the app went to the background: the next one goes on from the manifest
            if let interrupted {
                status.reach = .unreachable
                status.problem = interrupted
            }
        } catch {
            status.reach = .reachable
            status.problem = Self.describe(error)
        }
        status.syncing = false
        status.collection = nil
        let (done, total) = progress.value
        status.done = done
        status.total = total
        publish(status)         // the sync's end said at once, the count of what still waits after it
        if let n = await countPending() {
            status.pending = n
            publish(status)
        }
    }

    private func tick(_ progress: HubProgress) async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: Self.progressEvery)
            guard !Task.isCancelled, status.syncing else { return }
            let (done, total) = progress.value
            if done != status.done || total != status.total {
                status.done = done
                status.total = total
                publish(status)
            }
        }
    }

    // MARK: The network

    private var network: String?
    private var interrupted: String?

    /// The device's network as NWPathMonitor last told it (HubService), as a line that differs when the path does
    /// (`signature`: its status and interfaces). A sync running when it goes or changes (Wi-Fi to cellular, the VPN
    /// up again) has its requests on a path that may never answer, each waiting out its timeout, so it stops now: no
    /// network is "Can't reach it" at once, and the live loop syncs again over the new path. The first report is only
    /// where things stand.
    func networkChanged(available: Bool, signature: String) {
        guard signature != network else { return }
        let first = network == nil
        network = signature
        if first { return }
        if let running {
            interrupted = available ? "The network changed during the sync" : "No network"
            running.cancel()
        }
        kick()
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case HubProblem.offline(let s), HubProblem.serverChanged(let s): s
        case HubProblem.hub(_, let code, let message): "\(message) (\(code))"
        case HubProblem.conflict: "A conflict the sync couldn't settle"
        default: error.localizedDescription
        }
    }

    // MARK: Live, while the app is open

    /// Syncs, then listens to the Hub until it changes (or a change here, or the next try when it can't be reached),
    /// and again, until the task is cancelled (the app leaves the foreground)
    func live() async {
        var fails = 0, due = true
        while !Task.isCancelled {
            if due {
                kicked = false
                await sync()
                if Task.isCancelled { return }
            }
            // A kick while that sync ran (a change here, a new address) had no wait to cut short: sync again now
            if kicked {
                due = true
                continue
            }
            let pause: Task<Bool, Never>
            if status.reach == .reachable && status.problem == nil {
                fails = 0
                pause = Task { [weak self] in await self?.listen() ?? false }
            } else if status.reach == .noHub {
                pause = Task { await Self.sleep(3600) }     // until an address comes (setURL kicks)
            } else {
                // Out of reach (or an error): try again a little later each time; the try is a sync, which sends
                // what waited here meanwhile
                fails = min(fails + 1, Self.retry.count)
                let seconds = Self.retry[fails - 1]
                pause = Task { await Self.sleep(seconds) }
            }
            idle = pause
            let news = await withTaskCancellationHandler {
                await pause.value
            } onCancel: {
                pause.cancel()
            }
            idle = nil
            // A quiet Hub's wait that ended with nothing new is only another wait, not a sync
            due = news || kicked || status.reach != .reachable || status.problem != nil
        }
    }

    private var kicked = false

    /// Cuts the live loop's wait short: a sync now (or right after the one running)
    func kick() {
        kicked = true
        idle?.cancel()
    }

    /// One waiting changes request a collection, all at once; true when one brings a change from elsewhere (or fails:
    /// then the sync finds out why)
    private func listen() async -> Bool {
        guard let url else { return false }
        let client = HubClient(base: url, server: status.server, session: session, timeout: timeout)
        let asks = rules.map { rule in (rule, HubManifest.load(folder, rule.name)) }
        return await withTaskGroup(of: Bool.self) { group in
            for (rule, man) in asks {
                group.addTask {
                    do {
                        let page = try await client.changes(rule.name, since: man.cursor, wait: Self.wait)
                        // Not this device's own writes coming back (the manifest has their version already)
                        return page.changes.contains { c in
                            rule.accept(c.path) && !((man.entry(c.path)?.v ?? -1) >= c.version)
                        }
                    } catch is CancellationError {
                        return false
                    } catch {
                        return true
                    }
                }
            }
            for await news in group where news {
                group.cancelAll()
                return true
            }
            return false
        }
    }

    private static func sleep(_ seconds: UInt64) async -> Bool {
        try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
        return false
    }
}
