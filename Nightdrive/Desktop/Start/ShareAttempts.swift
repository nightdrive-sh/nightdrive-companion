/// The Desktop's starts and closes, in the order they were asked (#4780): which start's answer is still wanted, and
/// which share must be stopped on the computer.
///
/// A close while a start is on its way sends its stop at once, but that stop may reach the computer before the start
/// does: the start then makes a share (and Extend's screen) no one connects to, which waited on the computer for its
/// idle timeout. So a start whose answer comes after a close, with no newer start since, stops that share. A newer
/// start doesn't: its own share would be the one stopped, and the computer replaces the old one with it anyway.
struct ShareAttempts: Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        case use        // the latest wish: connect to it
        case stop       // closed since: end the share it made
        case ignore     // another start came since: it is the one that counts
    }

    private var count = 0
    private var latestStart = 0

    /// A start asked for: its number, for its answer
    mutating func start() -> Int {
        count += 1
        latestStart = count
        return count
    }

    /// A close: every start on its way is no longer wanted
    mutating func close() {
        count += 1
    }

    /// What to do with start `n`'s share once the computer made it
    func made(_ n: Int) -> Outcome {
        if n == count { return .use }
        return n == latestStart ? .stop : .ignore
    }

    /// Start `n` failed: whether its failure is still the one to show
    func failed(_ n: Int) -> Bool {
        n == count
    }
}
