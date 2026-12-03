import Foundation

/// How far a running sync is, for the status's "Syncing… n/m" (Nightdrive #4380): each collection's HubSync adds what
/// it found to do (`plan`) and what it did (`step`), and the engine reads it a few times a second. A first sync of the
/// Inbox fetches thousands of files one by one, minutes on a phone, and without this the line said nothing meanwhile.
///
/// A class behind a lock, as the collections' actors run apart from the engine's and only add to it.
final class HubProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var done = 0, total = 0
    /// Called with the steps done so far after each step: the tests' handle on a sync half way (none in the app)
    private let observe: (@Sendable (Int) -> Void)?

    init(observe: (@Sendable (Int) -> Void)? = nil) {
        self.observe = observe
    }

    /// n more to do (fewer when negative: a guess put right), never fewer than are done
    func plan(_ n: Int) {
        lock.withLock { total = max(done, total + n) }
    }

    func step() {
        let now = lock.withLock {
            done += 1
            total = max(total, done)
            return done
        }
        observe?(now)
    }

    var value: (done: Int, total: Int) {
        lock.withLock { (done, total) }
    }
}
