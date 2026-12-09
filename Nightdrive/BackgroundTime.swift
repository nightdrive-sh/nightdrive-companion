import UIKit

/// Work that must finish though the app is on its way out (the half minute iOS gives it): the Hub's sync of what was
/// just changed, the Desktop's stop of the computer's share (#4780). Without it a request made as the app goes to the
/// background waits, suspended, until the app comes back.
@MainActor
enum BackgroundTime {
    static func run(_ name: String, _ work: @escaping @Sendable () async -> Void) {
        let end = begin(name)
        Task {
            await work()
            end()
        }
    }

    /// The time asked for now; the function returned gives it back (once, however often it is called)
    static func begin(_ name: String) -> () -> Void {
        let end = Once()
        let id = UIApplication.shared.beginBackgroundTask(withName: name) { end.run() }
        end.action = { UIApplication.shared.endBackgroundTask(id) }
        return { end.run() }
    }
}

/// An action run at most once, from whichever comes first (HubService's background refresh uses it too)
@MainActor
final class Once {
    var action: (() -> Void)?

    func run() {
        let a = action
        action = nil
        a?()
    }
}
