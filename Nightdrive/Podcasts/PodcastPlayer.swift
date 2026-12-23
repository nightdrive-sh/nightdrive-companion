import AVFoundation
import UIKit

/// The app's own podcast player (Nightdrive #5741): one episode at a time through AVPlayer, on this device, the computer
/// on or off. Native, as a page can't go on with the screen locked; the page's view and the lock screen (and later
/// CarPlay) only press its buttons.
///
/// The rules are the computer's window's (plugins/podcasts/app/Player.qml):
/// - The place is saved as it starts, every half minute, and at each pause, seek and end, for the Hub to carry; behind a
///   locked screen Podcasts' collection alone is synced at each save (HubEngine.sync(only:)).
/// - While it is paused the place is the saved one, so what another device played further is gone on from.
/// - Started on another device meanwhile, it stops here: one place, one listener.
/// - An episode heard to its end is heard, and Up Next's first one that can play here goes on.
@MainActor
final class PodcastPlayer: NSObject {
    static let shared = PodcastPlayer()
    private static let saveEvery: TimeInterval = {
        #if DEBUG
        let asked = UserDefaults.standard.double(forKey: "podcasts.saveEvery")     // tools/podcasts-sim.sh's
        if asked > 0 { return asked }
        #endif
        return 30
    }()

    /// The episode the sound is of (its snapshot), nil before the first
    private(set) var episode: PodcastsCopy.JSON?
    private(set) var playing = false            // it plays, or will once the sound has come
    private(set) var loading = false            // started, no sound yet
    /// Every state, for the page (PodcastsBridge); and what went wrong, in words
    var changed: () -> Void = {}
    var trouble: (String) -> Void = { _ in }

    private let player = AVPlayer()
    private let lockScreen = PodcastLockScreen()
    private var length = 0.0                    // its real length, once known
    private var target: Double?                 // where it goes, until the sound is there
    private var savedAt = Date.distantPast
    private var saving = 0                      // saves on their way: until they are in, a later place may be one's own
    private var stamp = 0                       // `at` of the last place written here: a later one is another device's
    private var own = false                     // the place here is newer than the saved one
    private var generation = 0                  // a start or a stop later than the one that waited
    private var held = false                    // dictation has the sound for a moment, whether one plays or not
    private var interrupted = false             // a call paused it: iOS says when to go on
    private var watchers: [NSKeyValueObservation] = []
    private var itemWatcher: NSKeyValueObservation?
    private var seekSave: Task<Void, Never>?
    private var writes: Task<Void, Never>?      // the last save on its way to the copy: they go in one after another

    private var copy: PodcastsCopy { PodcastsAPI.copy }
    var id: String { episode.map(PodcastsMerge.id) ?? "" }

    override init() {
        super.init()
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible       // a video podcast's sound goes on too
        player.allowsExternalPlayback = false
        // Called back on the main queue as asked, which is the main actor's
        player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        watchers = [player.observe(\.timeControlStatus) { [weak self] _, _ in Task { @MainActor in self?.looked() } }]
        hear(AVPlayerItem.didPlayToEndTimeNotification) { p, n in if n == p.player.currentItem.map(ObjectIdentifier.init) { p.reachedEnd() } }
        hear(AVPlayerItem.failedToPlayToEndTimeNotification) { p, n in
            if n == p.player.currentItem.map(ObjectIdentifier.init) { p.broke(p.player.currentItem?.error) }
        }
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated { self?.interruption(type, goOn: options.contains(.shouldResume)) }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            // The headphones out: it doesn't go on from the speaker
            let gone = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            MainActor.assumeIsolated { if gone { self?.pause() } }
        }
    }

    private func hear(_ name: Notification.Name, _ act: @escaping @MainActor @Sendable (PodcastPlayer, ObjectIdentifier?) -> Void) {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
            let item = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { if let self { act(self, item) } }
        }
    }

    // MARK: Where it is

    /// Where the sound is
    private var here: Double {
        if let target { return target }
        let t = player.currentTime().seconds
        return t.isFinite ? max(0, t) : 0
    }

    /// The place as the page shows it: the sound's while it is newer than the saved one
    var position: Double {
        own ? here : id.isEmpty ? 0 : PodcastsMerge.number(copy.place(id)["place"]) ?? 0
    }

    var duration: Double {
        if length > 0 { return length }
        let saved = id.isEmpty ? 0 : PodcastsMerge.number(copy.place(id)["secs"]) ?? 0
        return saved > 0 ? saved : PodcastsMerge.number(episode?["secs"]) ?? 0
    }

    // MARK: Buttons

    /// ep plays: from its place on, or from the start when that is at its very end
    func play(_ ep: String) {
        if ep == id, playing { return }
        start { ep }
    }

    /// which: asked once the copy is fresh
    private func start(_ which: @escaping () -> String?) {
        if playing { halt(); save() }
        interrupted = false
        generation += 1
        let mine = generation, awake = BackgroundTime.begin("Podcast's start")
        Task {
            defer { awake() }
            await PodcastsAPI.fresh()
            guard mine == generation else { return }
            guard let ep = which() else { return trouble("There is nothing to go on with") }
            PodcastDownloads.shared.spared = ep
            defer { PodcastDownloads.shared.spared = "" }
            do {
                let snap = try await copy.start(ep, PodcastsAPI.change)
                guard mine == generation else { return }
                await begin(snap)
            } catch {
                trouble(error.localizedDescription)
            }
            PodcastDownloads.shared.follow()
        }
    }

    /// Goes on with what played last, here or elsewhere
    func resume() {
        guard !playing else { return }
        start { self.copy.now.map(PodcastsMerge.id) }
    }

    func toggle() { if playing { pause() } else { resume() } }

    func pause() {
        interrupted = false
        guard playing else { return }
        halt()
        save(last: true)
    }

    /// It stops and leaves the place to the caller, who writes one of its own over it: every save on its way is in first,
    /// as the later of two writes is the one that holds
    func leave() async {
        interrupted = false
        seekSave?.cancel()
        if playing { halt() }
        own = false
        target = nil
        await writes?.value
    }

    /// ep's place put elsewhere from the page's menu: true when it plays, as the sound then goes there and is saved from
    /// here; else the place is the caller's to write
    func put(_ ep: String, at to: Double) async -> Bool {
        guard ep == id else { return false }
        if playing { seek(to: to); return true }
        await leave()
        return false
    }

    func seek(to t: Double) {
        guard !id.isEmpty || resumeEpisode() else { return }
        let to = max(0, duration > 0 ? min(duration - 1, t) : t)
        if !own, !playing { target = to }       // paused: the player may hold an older place, or no sound at all yet
        own = true
        let waits = target != nil || player.currentItem == nil || loading     // moved there once it can be
        target = to
        if !waits { move(to) }
        show()
        // A few skips in a row are one save
        seekSave?.cancel()
        seekSave = Task {
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { save(last: !playing) }
        }
    }

    func skip(by seconds: Double) {
        guard !id.isEmpty || resumeEpisode() else { return }
        if playing || own { return seek(to: position + seconds) }
        // Paused, on from the place as it is now: another device may have played it since
        Task {
            await PodcastsAPI.fresh()
            seek(to: position + seconds)
        }
    }

    /// What played last, taken as this player's without a sound: its place can be moved while it is paused
    private func resumeEpisode() -> Bool {
        guard let now = copy.now else { return false }
        episode = now
        length = 0
        return true
    }

    /// Dictation takes the sound for a moment, and gives it back
    func hold(_ on: Bool) {
        guard on != held else { return }
        held = on
        guard playing else { return }
        if on { player.pause() } else { sound(true) }
    }

    // MARK: The sound

    @discardableResult
    private func sound(_ on: Bool) -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            if on, held { return true }         // once dictation ends (hold)
            if on {
                try session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
                try session.setActive(true)
                player.play()
            } else {
                player.pause()
                // Not while the app's recorder or dictation has it: deactivated, the session would stop them
                if !PhoneRecorder.shared.busy, !held, !interrupted { try session.setActive(false, options: .notifyOthersOnDeactivation) }
            }
            return true
        } catch {
            return !on
        }
    }

    private func begin(_ snap: PodcastsCopy.JSON) async {
        guard !PhoneRecorder.shared.busy else { return trouble("Recorder is recording: save it first") }
        let ep = PodcastsMerge.id(snap), mine = generation
        let same = ep == id && player.currentItem != nil && player.currentItem?.status != .failed
        if !same {
            player.replaceCurrentItem(with: nil)
            length = 0
            stamp = 0
        }
        episode = snap
        let from = own && ep == id && target != nil ? target! : PodcastsMerge.number(copy.place(ep)["place"]) ?? 0
        target = duration > 0 && from > duration - 3 ? 0 : from
        own = true
        playing = true
        loading = true
        // The screen may be locked: between two episodes no sound keeps the app awake while the next one is asked for
        let awake = BackgroundTime.begin("Podcast's start")
        defer { awake() }
        save()
        show()
        if !same {
            do {
                let item = try await makeItem(ep, snap)
                guard mine == generation, playing else { return }
                itemWatcher = item.observe(\.status) { [weak self] _, _ in Task { @MainActor in self?.looked() } }
                player.replaceCurrentItem(with: item)
            } catch {
                if mine == generation { failed(PodcastNet.problem(error).message) }
                return
            }
        }
        guard sound(true) else { return failed("iOS didn't give it the sound") }
        looked()
    }

    private func makeItem(_ ep: String, _ snap: PodcastsCopy.JSON) async throws -> AVPlayerItem {
        let url: URL, options: [String: Any]
        if let file = PodcastDownloads.shared.file(ep) {
            (url, options) = (file, [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        } else {
            guard PodcastNet.reach != .none else { throw PodcastNet.Problem(message: "Not downloaded, and there is no network") }
            url = try await PodcastNet.sound(snap["url"] as? String ?? "", local: copy.isLocal(PodcastsCopy.podcast(of: ep)))
            let type = snap["type"] as? String ?? ""
            // An address without a kind in its name: the feed's word for it
            options = url.pathExtension.isEmpty && !type.isEmpty ? [AVURLAssetOverrideMIMETypeKey: type] : [:]
        }
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: options))
        item.audioTimePitchAlgorithm = .timeDomain
        return item
    }

    private func move(_ to: Double) {
        let time = CMTime(seconds: to, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] done in
            Task { @MainActor in
                guard let self, done, let target = self.target else { return }
                if target != to { return self.move(target) }        // skipped again meanwhile
                self.target = nil
                self.show()
            }
        }
    }

    /// The item or the player changed: its length known, the place moved to once it can be, the sound there or waited for
    private func looked() {
        guard let item = player.currentItem else { return }
        if item.status == .failed, playing { return broke(item.error) }
        if item.status == .readyToPlay {
            let d = item.duration.seconds
            if d.isFinite, d > 0, abs(d - length) > 0.5 { length = d }
            if let target, loading || playing { move(target) }
        }
        let waits = playing && !held && (item.status != .readyToPlay || player.timeControlStatus != .playing)
        if waits != loading {
            loading = waits
            show()
        }
    }

    private func tick() {
        guard playing, !loading, target == nil else { return }
        if Date().timeIntervalSince(savedAt) >= Self.saveEvery { save() }
        if UIApplication.shared.applicationState != .background { changed() }
    }

    /// The sound stops; saving the place is the caller's, as it may go on elsewhere
    private func halt() {
        generation += 1
        playing = false
        loading = false
        sound(false)
        show()
    }

    private func failed(_ why: String) {
        halt()
        save(last: true)
        player.replaceCurrentItem(with: nil)
        trouble(why)
    }

    private func broke(_ error: (any Error)?) {
        guard playing else { return }
        target = here       // the item goes, its place stays
        failed(error.map { PodcastNet.problem($0).message } ?? "The episode didn't play")
    }

    // MARK: Its end, and the next

    private func reachedEnd() {
        guard playing else { return }
        let ep = id, awake = BackgroundTime.begin("Podcast's end")
        generation += 1
        let mine = generation
        playing = false
        loading = false
        own = false
        target = nil
        Task {
            defer { awake() }
            await writes?.value         // a save just before the end isn't to come after it
            try? await copy.setPlayed(ep, true, PodcastsAPI.change)
            guard mine == generation else { return }
            player.replaceCurrentItem(with: nil)
            // Offline, one that isn't downloaded is passed by and stays in Up Next
            let next = copy.queue.map(PodcastsMerge.id).first { PodcastNet.reach != .none || PodcastDownloads.shared.file($0) != nil }
            PodcastDownloads.shared.spared = next ?? ""
            defer { PodcastDownloads.shared.spared = "" }
            if let next, let snap = try? await copy.start(next, PodcastsAPI.change), mine == generation {
                await begin(snap)
            } else {
                episode = nil
                length = 0
                sound(false)
                lockScreen.clear()
                changed()
                await sync(last: true)
            }
            PodcastDownloads.shared.follow()
        }
    }

    // MARK: Saving the place

    /// last: it stops here: the place goes to the Hub now, though the app may be put to sleep
    private func save(last: Bool = false) {
        guard own, !id.isEmpty else { return }
        seekSave?.cancel()
        savedAt = Date()
        let ep = id, at = here, secs = length
        let awake = last ? BackgroundTime.begin("Podcast's place") : {}
        saving += 1
        let before = writes
        let mine = Task {
            await before?.value
            let stamp = try? await copy.setPlace(ep, at, secs: secs, PodcastsAPI.change)
            saving -= 1
            guard let stamp else { return }
            if ep == id {
                self.stamp = max(self.stamp, stamp)
                // Paused, the saved place is the one: another device may go on from it
                if !playing, abs(here - at) < 0.05 { own = false; target = nil }
            }
        }
        writes = mine
        Task {
            defer { awake() }
            await mine.value
            await sync(last: last)
        }
    }

    /// In front the live sync has the change already (HubEngine.live)
    private func sync(last: Bool) async {
        guard UIApplication.shared.applicationState == .background, HubService.shared.hubURL != nil else { return }
        let engine = HubService.shared.engine
        if last { await engine.sync(only: PodcastsRule.collection) } else { Task { await engine.sync(only: PodcastsRule.collection) } }
    }

    /// A sync brought something of Podcasts': started or heard on another device, it stops here
    func pulled() {
        if playing {
            let now = copy.now.map(PodcastsMerge.id), place = copy.place(id)
            let theirs = saving == 0 && Int(PodcastsMerge.number(place["at"]) ?? 0) > stamp && place["by"] as? String != nil && stamp > 0
            if now != id {
                let by = copy.read(PodcastsMerge.now)?["by"] as? String ?? ""
                halt()
                if PodcastsMerge.bool(place["played"]) != true { save(last: true) }
                own = false
                if now != nil { trouble(by.isEmpty ? "It plays on another device" : "It plays on \(by)") }
            } else if theirs {
                halt()
                own = false
                target = nil
                trouble("It plays on \(place["by"] as? String ?? "another device")")
            }
        }
        changed()
    }

    // MARK: iOS

    private func interruption(_ type: AVAudioSession.InterruptionType?, goOn: Bool) {
        switch type {
        case .began where playing:
            interrupted = true          // before the halt: the session is left as it is, else iOS tells of no end
            halt()
            save(last: true)
        case .ended where interrupted:
            interrupted = false
            if goOn { resume() }
        default: break
        }
    }

    func settingsChanged() { lockScreen.lengths() }

    private func show() {
        if let e = episode {
            lockScreen.show(.init(id: id, title: e["title"] as? String ?? "", podcast: e["podcast"] as? String ?? "",
                                  image: e["image"] as? String ?? "", at: position, length: duration, playing: playing && !loading))
        }
        changed()
    }
}
