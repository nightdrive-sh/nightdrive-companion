import UIKit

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
        /// ms: one dropped, or asked for again, after this is no longer wanted (`gone`)
        let made: Int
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
    private var gone: [String: Int] = [:]       // {episode: ms}: a task made by then was cancelled, whatever iOS still says of it
    private var alone: Set<String> = []         // those on their way by themselves, over a free network only
    /// What the player is starting: out of Up Next already, and not yet what plays
    var spared = ""
    private var unread = false                  // the list is there but can't be read: the device not unlocked since it started
    /// Those asked for by hand, for the page to hear why one didn't come
    private var byHand: Set<String> = []
    private var told = Date.distantPast
    /// The page draws again; and hears what went wrong with one asked for by hand
    var changed: () -> Void = {}
    var trouble: (String) -> Void = { _ in }
    /// iOS's word that the app was started for the downloads' sake: called once they have been taken in
    var finished: (() -> Void)? {
        didSet { if finished != nil, allIn { tellFinished() } }
    }
    private var allIn = false                   // iOS said so before the app had its word to call
    private func tellFinished() {
        allIn = finished == nil
        let done = finished
        finished = nil
        done?()
    }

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
        read()
        if unread {
            NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil,
                                                   queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.unread else { return }
                    self.read()
                    self.save()
                    self.follow()
                    self.changed()
                }
            }
        }
        // Later: what came while the app was closed is told of first
        Task {
            try? await Task.sleep(for: .seconds(30))
            adopt()
        }
        session.getAllTasks { tasks in
            let jobs = tasks.compactMap { Self.job($0) }
            Task { @MainActor in
                for job in jobs where self.parts[job.id] == nil {
                    self.parts[job.id] = -1
                    if !job.hand { self.alone.insert(job.id) }
                }
                self.follow()
            }
        }
    }

    /// The list as it is on the disk, under what came meanwhile
    private func read() {
        guard let data = HubFolder.read(Self.list) else {
            unread = FileManager.default.fileExists(atPath: Self.list.path)
            return
        }
        unread = false
        kept.merge((try? JSONDecoder().decode([String: Kept].self, from: data)) ?? [:]) { new, _ in new }
    }

    /// Files the list doesn't have (the app ended between a file's move here and the list's save): taken in as Up
    /// Next's own, so that they play, and go when not needed, rather than fill the device unseen
    private func adopt() {
        guard !unread, let all = FileManager.default.enumerator(at: Self.sounds, includingPropertiesForKeys: nil) else { return }
        let listed = Set(kept.values.map(\.file))
        var found = false
        for case let url as URL in all where !url.hasDirectoryPath {
            let file = url.pathComponents.suffix(2).joined(separator: "/")
            guard !listed.contains(file) else { continue }
            let ep = (file as NSString).deletingPathExtension
            if PodcastsMerge.isEpisode(ep), kept[ep] == nil, parts[ep] == nil {
                kept[ep] = Kept(hand: false, since: 0, file: file)
                found = true
            } else if !PodcastsMerge.isEpisode(ep) || kept[ep] != nil {
                HubFolder.remove(url)
            }
        }
        guard found else { return }
        save()
        follow()
        changed()
    }

    nonisolated private static func job(_ task: URLSessionTask) -> Job? {
        task.taskDescription.flatMap { try? JSONDecoder().decode(Job.self, from: Data($0.utf8)) }
    }

    private func save() {
        guard !unread else { return }       // over a list not read yet, the others would be forgotten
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
        // Waiting for a free network, and now asked for by hand: begun again over any
        if hand, parts[ep] != nil, alone.contains(ep) { cancel(ep) }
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
            let job = Job(id: ep, hand: hand, since: moment(ep), ext: Self.ext(url, snap["type"] as? String ?? ""),
                          made: max(Self.ms, (gone[ep] ?? 0) + 1))
            if hand { alone.remove(ep) } else { alone.insert(ep) }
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
        cancel(ep)
        remove(ep)
        changed()
    }

    private static var ms: Int { Int(Date().timeIntervalSince1970 * 1000) }

    private func cancel(_ ep: String) {
        parts[ep] = nil
        alone.remove(ep)
        let now = max(Self.ms, (gone[ep] ?? 0) + 1)
        gone[ep] = now
        session.getAllTasks { tasks in
            for t in tasks { if let job = Self.job(t), job.id == ep, job.made <= now { t.cancel() } }
        }
    }

    /// The task is still the one wanted for its episode
    private func wanted(_ job: Job) -> Bool { job.made > gone[job.id] ?? 0 }

    private func remove(_ ep: String) {
        guard let k = kept.removeValue(forKey: ep) else { return }
        HubFolder.remove(HubFolder.join(Self.sounds, k.file))
        HubFolder.tidy(Self.sounds, k.file)
        save()
    }

    /// After anything changed (Up Next, a place, the network, a setting): what is no longer needed goes, and Up Next's
    /// first ones come
    func follow() {
        guard !unread else { return }       // nor can Up Next be read then
        let queue = copy.queue.map(PodcastsMerge.id), now = copy.now.map(PodcastsMerge.id)
        for (ep, k) in kept {
            let p = copy.place(ep)
            let heard = PodcastsMerge.bool(p["played"]) == true && Int(PodcastsMerge.number(p["at"]) ?? 0) > k.since
            if heard || (!k.hand && ep != now && ep != spared && !queue.contains(ep)) { remove(ep) }
        }
        guard PodcastSettings.downloads, PodcastNet.reach == .free else { return }
        for ep in queue.prefix(Self.ahead) where file(ep) == nil && parts[ep] == nil {
            if let at = failed[ep], Date().timeIntervalSince(at) < Self.again { continue }
            add(ep, hand: false)
        }
    }

    // MARK: From iOS

    private func came(_ job: Job, _ file: String) {
        guard wanted(job) else {
            if kept[job.id] == nil { HubFolder.remove(HubFolder.join(Self.sounds, file)) }
            return
        }
        alone.remove(job.id)
        if let old = kept[job.id], old.file != file { HubFolder.remove(HubFolder.join(Self.sounds, old.file)) }
        kept[job.id] = Kept(hand: job.hand || byHand.remove(job.id) != nil, since: job.since, file: file)
        parts[job.id] = nil
        save()
        changed()
        follow()
    }

    private func went(_ job: Job, _ part: Double) {
        guard parts[job.id] != nil, wanted(job) else { return }
        parts[job.id] = part
        if Date().timeIntervalSince(told) > 0.5 {
            told = Date()
            changed()
        }
    }

    private func ended(_ job: Job, _ why: String) {
        guard wanted(job), parts.removeValue(forKey: job.id) != nil else { return }
        alone.remove(job.id)
        fail(job.id, why)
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
        Task { @MainActor in self.went(job, part) }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask task: URLSessionDownloadTask, didFinishDownloadingTo at: URL) {
        guard let job = Self.job(task), PodcastsMerge.isEpisode(job.id) else { return }
        let http = task.response as? HTTPURLResponse
        guard let http, http.statusCode == 200, !PodcastNet.isPage(http.mimeType) else {
            let why = http?.statusCode == 200 ? "The server gave a web page, not the episode" : "The server answered \(http?.statusCode ?? 0)"
            Task { @MainActor in self.ended(job, why) }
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
            Task { @MainActor in self.ended(job, why) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let error, let job = Self.job(task) else { return }
        let why = PodcastNet.problem(error).message
        Task { @MainActor in self.ended(job, why) }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            self.allIn = true
            if self.finished != nil { self.tellFinished() }
        }
    }
}
