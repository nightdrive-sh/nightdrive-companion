#if DEBUG
import BackgroundTasks
import UIKit

/// A debug build's handle on the Hub's background refresh, for tools/refresh-sim.sh and BackgroundUITests (Nightdrive
/// #4382): launched with `-refreshprobe YES`, going to the background runs the refresh as iOS does on a phone after a
/// while away. The simulator has no BGTaskScheduler ("not available on this platform": no submit, no simulated
/// launch), so the probe calls the very handler HubService gave BGTaskScheduler.register, the way BGTaskScheduler
/// calls it: on a queue of its own, off the main thread. That is where build 126 trapped. "refreshprobe:" lines in
/// the log say what ran.
///
/// The handler is taken from inside BGTaskScheduler's register (install() swaps its method for one that keeps it),
/// not from a function of ours in between: Swift 6 checks a main actor closure's actor only where it is handed to an
/// API outside Swift 6's checking, as BGTaskScheduler is, so a wrapper of our own would leave the trap out of the test.
enum DebugRefreshProbe {
    static var on: Bool { UserDefaults.standard.bool(forKey: "refreshprobe") }
    /// What HubService.registerBackground handed to iOS
    nonisolated(unsafe) static var handler: ((BGTask) -> Void)?

    /// Before HubService registers: BGTaskScheduler's register keeps a copy of the handler here
    static func install() {
        guard on else { return }
        let cls = BGTaskScheduler.self
        let real = #selector(BGTaskScheduler.register(forTaskWithIdentifier:using:launchHandler:))
        let spy = #selector(BGTaskScheduler.probeRegister(forTaskWithIdentifier:using:launchHandler:))
        guard let a = class_getInstanceMethod(cls, real), let b = class_getInstanceMethod(cls, spy) else {
            return NSLog("refreshprobe: BGTaskScheduler's register not found")
        }
        method_exchangeImplementations(a, b)
    }

    @MainActor static func backgrounded() {
        guard on else { return }
        guard let handler else { return NSLog("refreshprobe: no handler registered") }
        // A task as iOS hands it over (BGAppRefreshTask's init is unavailable to Swift; the class makes one)
        guard let type = NSClassFromString("BGAppRefreshTask") as? NSObject.Type,
              let task = type.init() as? BGTask else { return NSLog("refreshprobe: no BGAppRefreshTask") }
        nonisolated(unsafe) let t = task
        // Awake for it, as iOS wakes the app for a refresh: a suspended app runs nothing
        let awake = UIApplication.shared.beginBackgroundTask(withName: "refreshprobe")
        NSLog("refreshprobe: launching the refresh off the main thread")
        let queue = DispatchQueue(label: "refreshprobe.bgtask")
        queue.asyncAfter(deadline: .now() + 1) { handler(t) }
        // iOS's time running out comes on its queue too: the refresh's expiration handler, called as iOS would
        queue.asyncAfter(deadline: .now() + 4) {
            NSLog("refreshprobe: expiring the refresh off the main thread")
            t.expirationHandler?()
            NSLog("refreshprobe: expiration handler ran")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { UIApplication.shared.endBackgroundTask(awake) }
    }

    static func launched(onMain: Bool) {
        guard on else { return }
        NSLog("refreshprobe: launch handler ran (main thread: %@)", onMain ? "yes" : "no")
    }

    static func completed(_ success: Bool) {
        NSLog("refreshprobe: completed success=%@", success ? "yes" : "no")
    }
}
extension BGTaskScheduler {
    /// Runs as BGTaskScheduler's register once install() has swapped them: keeps the handler, then registers it
    @objc fileprivate func probeRegister(forTaskWithIdentifier identifier: String, using queue: DispatchQueue?,
                                         launchHandler: @escaping (BGTask) -> Void) -> Bool {
        DebugRefreshProbe.handler = launchHandler
        return probeRegister(forTaskWithIdentifier: identifier, using: queue, launchHandler: launchHandler)
    }
}
#endif
