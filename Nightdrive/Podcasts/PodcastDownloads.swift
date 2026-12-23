import Foundation

/// The episodes on this device, for listening with no network (Nightdrive #5741): files in Application Support/Podcasts,
/// left out of the backup and never synced. One asked for by hand comes over any network and stays until it is heard after
/// that or removed; Up Next's come by themselves (a setting) over one that costs nothing, and go also when no longer in
/// Up Next, unless it is what plays: the rules of Nightdrive's plugins/podcasts/lib/media.py.
///
/// iOS fetches them (a background URLSession), so they come with the app closed too; what is on its way is in each task's
/// description, which outlives the app.
@MainActor
final class PodcastDownloads: NSObject {
    static let shared = PodcastDownloads()
    nonisolated static let session = "sh.nightdrive.app.podcasts"
    nonisolated private static let sizeMax: Int64 = 2 << 30       // bytes of one episode
    nonisolated private static let room: Int64 = 1 << 30          // left free on the device
    private static let ahead = 10               // Up Next's first ones: it may have hundreds
    private static let again: TimeInterval = 600

    /// What a download is, in its task's description
    private struct Job: Codable {
        let id: String
        let hand: Bool
        /// ms: heard after this, it goes
        let since: Int
        let ext: String
    }

    private struct Kept: Codable {
        var hand: Bool
        var since: Int
        var file: String
    }

    nonisolated static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Podcasts", isDirectory: true)
    nonisolated private static let sounds = folder.appendingPathComponent("episodes", isDirectory: true)
    private static let list = folder.appendingPathComponent("downloads.json")

    private var kept: [String: Kept] = [:]
    /// On their way: 0–1, below 0 while the size isn't known; asked for but not begun: `starting`
    private(set) var parts: [String: Double] = [:]
    private var starting: Set<String> = []
    private var failed: [String: Date] = [:]
    /// Those asked for by hand, for the page to hear why one didn't come
    private var byHand: Set<String> = []
    private var told = Date.distantPast
    /// The page draws again; and hears what went wrong with one asked for by hand
    var changed: () -> Void = {}
    var trouble: (String) -> Void = { _ in }
    /// iOS's word that the app was started for the downloads' sake: called once they have been taken in
    var finished: (() -> Void)?

    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: Self.session)
        c.sessionSendsLaunchEvents = true
        c.httpCookieStorage = nil
        c.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()

    private var copy: PodcastsCopy { PodcastsAPI.copy }

    /// At the app's start: what came while it was closed is taken in, and what is on its way known
    func start() {
        kept = (try? JSONDecoder().decode([String: Kept].self, from: Data(contentsOf: Self.list))) ?? [:]
        session.getAllTasks { tasks in
            let ids = tasks.compactMap { Self.job($0)?.id }
            Task { @MainActor in
                for id in ids where self.parts[id] == nil { self.parts[id] = -1 }
                self.follow()
            }
        }
    }

    nonisolated private static func job(_ task: URLSessionTask) -> Job? {
        task.taskDescription.flatMap { try? JSONDecoder().decode(Job.self, from: Data($0.utf8)) }
    }

    private func save() {
        try? HubFolder.write(Self.list, (try? JSONEncoder().encode(kept)) ?? Data("{}".utf8))
        var folder = Self.folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    // MARK: What is here

    /// The episode's file, when it is here
    func file(_ ep: String) -> URL? {
        guard let k = kept[ep] else { return nil }
        let url = HubFolder.join(Self.sounds, k.file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// {episode: bytes} of those here
    var have: [String: Int] {
        kept.keys.reduce(into: [:]) { out, ep in
            guard let url = file(ep) else { return }
            out[ep] = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        }
    }

    var coming: [String: Double] {
        starting.reduce(into: parts) { out, ep in if out[ep] == nil { out[ep] = -1 } }
    }

    // MARK: Getting them

    /// Now (ms), or when its place was last changed if that is later: another device's clock may be ahead
    private func moment(_ ep: String) -> Int { PodcastsMerge.stamp(Date(), copy.place(ep)["at"]) }

    func add(_ ep: String, hand: Bool = true) {
        if hand {
            byHand.insert(ep)
            failed[ep] = nil
        }
        if file(ep) != nil {
            if hand { kept[ep]?.hand = true; save() }
            return changed()
        }
        guard parts[ep] == nil, !starting.contains(ep) else { return }
        starting.insert(ep)
        changed()
        Task { await begin(ep, hand: hand) }
    }

    private func begin(_ ep: String, hand: Bool) async {
        do {
            let snap = try copy.find(ep), local = copy.isLocal(PodcastsCopy.podcast(of: ep))
            let free = try? Self.folder.deletingLastPathComponent()
                .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
            if let free, free < Self.room { throw PodcastNet.Problem(message: "This device is nearly full") }
            let url = try await PodcastNet.sound(snap["url"] as? String ?? "", local: local)
            guard starting.contains(ep) else { return }     // dropped meanwhile
            var request = URLRequest(url: url)
            request.allowsExpensiveNetworkAccess = hand
            request.allowsConstrainedNetworkAccess = hand
            let task = session.downloadTask(with: request)
            let job = Job(id: ep, hand: hand, since: moment(ep), ext: Self.ext(url, snap["type"] as? String ?? ""))
            task.taskDescription = String(decoding: try JSONEncoder().encode(job), as: UTF8.self)
            starting.remove(ep)
            parts[ep] = -1
            task.resume()
        } catch {
            starting.remove(ep)
            fail(ep, PodcastNet.problem(error).message)
        }
        changed()
    }

    /// The player tells the kind of a file by its name
    private static func ext(_ url: URL, _ type: String) -> String {
        let known = ["mp3", "m4a", "m4b", "aac", "flac", "wav", "mp4", "m4v", "mov"], given = url.pathExtension.lowercased()
        if known.contains(given) { return given }
        return ["audio/mp4": "m4a", "audio/x-m4a": "m4a", "audio/m4a": "m4a", "audio/aac": "aac", "audio/flac": "flac", "audio/wav": "wav",
                "video/mp4": "mp4", "video/x-m4v": "m4v", "video/quicktime": "mov"][type] ?? "mp3"
    }

    private func fail(_ ep: String, _ why: String) {
        failed[ep] = Date()
        if byHand.remove(ep) != nil { trouble(why) }
    }

    /// Stops one on its way, removes one that is here
    func drop(_ ep: String) {
        failed[ep] = Date()         // Up Next's: not begun again by itself at once
        byHand.remove(ep)
        starting.remove(ep)
        parts[ep] = nil
        session.getAllTasks { tasks in for t in tasks where Self.job(t)?.id == ep { t.cancel() } }
        remove(ep)
        changed()
    }

    private func remove(_ ep: String) {
        guard let k = kept.removeValue(forKey: ep) else { return }
        HubFolder.remove(HubFolder.join(Self.sounds, k.file))
        HubFolder.tidy(Self.sounds, k.file)
        save()
    }

    /// After anything changed (Up Next, a place, the network, a setting): what is no longer needed goes, and Up Next's
    /// first ones come
    func follow() {
        let queue = copy.queue.map(PodcastsMerge.id), now = copy.now.map(PodcastsMerge.id)
        for (ep, k) in kept {
            let p = copy.place(ep)
            let heard = PodcastsMerge.bool(p["played"]) == true && Int(PodcastsMerge.number(p["at"]) ?? 0) > k.since
            if heard || (!k.hand && ep != now && !queue.contains(ep)) { remove(ep) }
        }
        guard PodcastSettings.downloads, PodcastNet.reach == .free else { return }
        for ep in queue.prefix(Self.ahead) where file(ep) == nil && parts[ep] == nil {
            if let at = failed[ep], Date().timeIntervalSince(at) < Self.again { continue }
            add(ep, hand: false)
        }
    }

    // MARK: From iOS

    private func came(_ job: Job, _ file: String) {
        if let old = kept[job.id], old.file != file { HubFolder.remove(HubFolder.join(Self.sounds, old.file)) }
        kept[job.id] = Kept(hand: job.hand || byHand.remove(job.id) != nil, since: job.since, file: file)
        parts[job.id] = nil
        save()
        changed()
        follow()
    }

    private func went(_ ep: String, _ part: Double) {
        guard parts[ep] != nil else { return }      // dropped meanwhile
        parts[ep] = part
        if Date().timeIntervalSince(told) > 0.5 {
            told = Date()
            changed()
        }
    }

    private func ended(_ ep: String, _ why: String) {
        guard parts.removeValue(forKey: ep) != nil else { return }
        fail(ep, why)
        changed()
    }
}

/// iOS calls these on the session's own queue; what they need of the state goes on to the main actor
extension PodcastDownloads: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask task: URLSessionDownloadTask, didWriteData new: Int64,
                                totalBytesWritten got: Int64, totalBytesExpectedToWrite size: Int64) {
        guard let job = Self.job(task) else { return }
        if got > Self.sizeMax || size > Self.sizeMax { task.cancel() }
        let part = size > 0 ? Double(got) / Double(size) : -1
        Task { @MainActor in self.went(job.id, part) }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask task: URLSessionDownloadTask, didFinishDownloadingTo at: URL) {
        guard let job = Self.job(task), PodcastsMerge.isEpisode(job.id) else { return }
        let http = task.response as? HTTPURLResponse
        guard let http, http.statusCode == 200, !PodcastNet.isPage(http.mimeType) else {
            let why = http?.statusCode == 200 ? "The server gave a web page, not the episode" : "The server answered \(http?.statusCode ?? 0)"
            Task { @MainActor in self.ended(job.id, why) }
            return
        }
        // Moved here, before this returns: iOS takes its file away then
        let file = "\(job.id).\(job.ext)", to = HubFolder.join(Self.sounds, file)
        do {
            try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            HubFolder.remove(to)
            try FileManager.default.moveItem(at: at, to: to)
            Task { @MainActor in self.came(job, file) }
        } catch {
            let why = error.localizedDescription
            Task { @MainActor in self.ended(job.id, why) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let error, let job = Self.job(task) else { return }
        let why = PodcastNet.problem(error).message
        Task { @MainActor in self.ended(job.id, why) }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            self.finished?()
            self.finished = nil
        }
    }
}
