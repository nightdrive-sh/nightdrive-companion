import BackgroundTasks
import Network
import Observation
import UIKit

/// The app's Hub sync for its views: HubEngine (Nightdrive/Hub) with the app's copy, its status as SwiftUI sees it,
/// and when it runs:
///
/// - In the foreground, the live loop: a sync, then a waiting changes request, so another device's change is here
///   within a second and one made here goes at once (HubEngine.live).
/// - Going to the background, one last sync with the time iOS gives for it, so what was just changed isn't left behind.
/// - In the background, now and then as iOS sees fit (BGAppRefreshTask, ~15 minutes at the earliest): a sync, so the
///   copy is fresh when the app opens and a change made offline leaves once the network is back.
@MainActor @Observable
final class HubService {
    nonisolated static let refreshTask = "sh.nightdrive.app.hub-sync"
    static let refreshEvery: TimeInterval = 15 * 60

    static let shared = HubService()

    private(set) var status = HubStatus()
    let engine: HubEngine
    private var live: Task<Void, Never>?
    /// The network coming back (or changing) is a sync at once, not at the end of the retry's pause (up to a minute),
    /// and a sync running when it goes or changes stops instead of waiting out its requests (HubEngine.networkChanged)
    private let path = NWPathMonitor()

    private init() {
        let (stream, out) = AsyncStream<HubStatus>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let device = UIDevice.current.model
        engine = HubEngine(folder: .appDefault(device: device), rules: [TasksRule(device: device), NotesRule(device: device),
                                                                  InboxRule(), SnapshotRule(),
                                                                  // Before Recorder's, whose upload may take minutes
                                                                  PodcastsRule(pulled: { Task { @MainActor in PodcastsAPI.pulled() } }),
                                                                  RecorderInRule(device: RecorderAPI.deviceID),
                                                                  RecorderTextRule()], url: nil,
                           publish: { out.yield($0) })
        Task { [weak self] in
            for await s in stream { self?.status = s }
        }
        let engine = engine
        path.pathUpdateHandler = { p in
            // Its interfaces too: Tailscale's tunnel coming back, or Wi-Fi giving way to cellular, keeps .satisfied
            let line = "\(p.status) " + p.availableInterfaces.map(\.name).joined(separator: ",")
            let available = p.status == .satisfied
            Task { await engine.networkChanged(available: available, signature: line) }
        }
        path.start(queue: DispatchQueue(label: "hub.path"))
    }

    /// The Hub's address as last set: the Tasks view goes to the copy once there is one (TasksAPI), from the first
    /// request on, before the engine's status says so
    private(set) var hubURL: URL?

    func setHub(_ url: URL?) {
        hubURL = url
        Task { await engine.setURL(url) }
    }

    /// A sync now: the live loop's wait cut short, or a sync of its own when the loop isn't running. Places shows it
    /// running (status.syncing) and doesn't offer this meanwhile
    func syncNow() {
        status.syncing = true       // at once, before the engine's first word: the button turns into the spinner
        let engine = engine
        if live == nil {
            Task { await engine.sync() }
        } else {
            Task { await engine.kick() }
        }
    }

    // MARK: When it runs

    func enteredForeground() {
        guard live == nil else { return }
        let engine = engine
        live = Task { await engine.live() }
    }

    func enteredBackground() {
        live?.cancel()
        live = nil
        scheduleRefresh()
        #if DEBUG
        DebugRefreshProbe.backgrounded()
        #endif
        // What was just changed goes now, in the half minute iOS gives an app on its way out
        let engine = engine
        BackgroundTime.run("Hub sync") { await engine.sync() }
    }

    /// Registers the background sync with iOS; before the app has finished launching (NightdriveApp's init)
    static func registerBackground() {
        #if DEBUG
        DebugRefreshProbe.install()
        #endif
        // @Sendable: iOS calls the handler on a queue of its own (using: nil), off the main thread. Without it a
        // closure written here, in this @MainActor type, is the main actor's, and Swift 6 checks that where it runs:
        // a trap the first time iOS woke the app for a refresh, which the user saw as a crash on coming back to it
        // (build 126, Nightdrive #4382). Not the main actor's, it hops there itself.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshTask, using: nil) { @Sendable task in
            #if DEBUG
            DebugRefreshProbe.launched(onMain: Thread.isMainThread)
            #endif
            nonisolated(unsafe) let task = task
            Task { @MainActor in HubService.shared.refresh(task) }
        }
    }

    private func refresh(_ task: BGTask) {
        scheduleRefresh()
        let engine = engine
        // Completed once: by the sync's end, or by iOS's time running out (the sync goes on from the manifest later)
        nonisolated(unsafe) let task = task
        let ok = Once(), failed = Once()
        ok.action = { task.setTaskCompleted(success: true); failed.action = nil }
        failed.action = { task.setTaskCompleted(success: false); ok.action = nil }
        #if DEBUG
        // The probe's task is a stand-in BGTaskScheduler doesn't know (its setTaskCompleted throws): only logged
        if DebugRefreshProbe.on {
            ok.action = { DebugRefreshProbe.completed(true); failed.action = nil }
            failed.action = { DebugRefreshProbe.completed(false); ok.action = nil }
        }
        #endif
        // Called on iOS's queue too, so not the main actor's either (@Sendable, as the launch handler above)
        task.expirationHandler = { @Sendable in Task { @MainActor in failed.run() } }
        Task {
            // A crossing nobody took when it happened (LocationCenter) goes now too
            async let places: Void = LocationCenter.shared.watcher.flush()
            let s = await engine.sync()
            await places
            (s.reach == .reachable && s.problem == nil ? ok : failed).run()
        }
    }

    private func scheduleRefresh() {
        let req = BGAppRefreshTaskRequest(identifier: Self.refreshTask)
        req.earliestBeginDate = Date().addingTimeInterval(Self.refreshEvery)
        // Fails in the simulator (no background refresh there) and when the user turned Background App Refresh off
        try? BGTaskScheduler.shared.submit(req)
    }
}
