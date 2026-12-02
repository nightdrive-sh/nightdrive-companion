#if DEBUG
import Foundation

/// A debug build's handle on the Hub sync, for tools/hub-sim.sh: launched with `-hubprobe YES`, every change of the
/// sync's status is an NSLog line starting "hubprobe:", which the simulator's log shows; `-hub.write PATH=TEXT` writes
/// a task file into the copy at launch, as a view of the app would (HubEngine.write), and `-hub.url URL` sets the Hub
/// (Places).
enum DebugHub {
    static func run(_ engine: HubEngine) async {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "hubprobe") else { return }
        NSLog("hubprobe: start")
        if let w = defaults.string(forKey: "hub.write"), let eq = w.firstIndex(of: "=") {
            let path = String(w[..<eq]), text = String(w[w.index(after: eq)...])
            do {
                try await engine.write("tasks", path, Data(text.utf8))
                NSLog("hubprobe: wrote %@", path)
            } catch {
                NSLog("hubprobe: write failed: %@", String(describing: error))
            }
        }
        var last: HubStatus?
        while !Task.isCancelled {
            let s = await engine.status
            if s != last {
                last = s
                let files = s.reports.map { "\($0.collection) fetched \($0.fetched) sent \($0.sent)" }
                NSLog("hubprobe: reach=%@ pending=%d synced=%@ problem=%@ %@", "\(s.reach)", s.pending,
                      s.lastSync.map { "\($0)" } ?? "never", s.problem ?? "none", files.joined(separator: ", "))
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }
}
#endif
