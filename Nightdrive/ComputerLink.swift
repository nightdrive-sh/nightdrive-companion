import Foundation

/// Whether the computer answers, as the page in the app's copy needs to know (Nightdrive #4071), and when it last did.
/// A look is a sync of the copy (WebCopy): the computer's manifest says it is on and brings the page's new files at
/// once. Looks come at the start, when the app is back in front, when the page loads (fresh), and while the computer is off, when the page asks
/// for it (its stream tries again every few seconds), at most every `recheckEvery`. Any answer that comes through the
/// page's own requests (AppScheme) counts too, and a request that can't reach it says it is off: the next ones get
/// "isn't on" at once instead of each waiting for a timeout.
@MainActor
final class ComputerLink {
    enum State: Equatable {
        case unknown
        case on
        case off(String)        // why, in words for the user
        case old                // a Nightdrive before #4071: no manifest, the page is opened from the computer itself
    }

    static let timeout: TimeInterval = 6
    static let recheckEvery: TimeInterval = 10
    /// A look this recent is the page's load's too (fresh)
    static let freshFor: TimeInterval = 2
    /// The last-seen time is written down at most this often while the page's stream keeps coming
    private static let saveEvery: TimeInterval = 5

    let machine: URL
    let copy: WebCopy
    private(set) var state: State = .unknown
    private var checking: Task<Void, Never>?
    private var checkedAt = Date.distantPast
    private var savedAt = Date.distantPast
    private var seenNow: Date?

    init(machine: URL, copy: WebCopy? = nil) {
        self.machine = machine
        // The demo's computer is answered in the app: the copy's own session must list it, or a clean install's first
        // sync looks for its address on the network (#5770)
        self.copy = copy ?? WebCopy.appDefault(machine: machine, protocols: [DemoProtocol.self])
    }

    var name: String { Places.name(machine) }

    private var seenKey: String { "seen.\(machine.host ?? "")-\(machine.port ?? 443)" }

    /// When the computer last answered, here or on an earlier run
    var seen: Date? {
        seenNow ?? (UserDefaults.standard.object(forKey: seenKey) as? Date)
    }

    func heard() {
        state = .on
        let now = Date()
        seenNow = now
        if now.timeIntervalSince(savedAt) >= Self.saveEvery {
            savedAt = now
            UserDefaults.standard.set(now, forKey: seenKey)
        }
    }

    func lost(_ error: Error) {
        if let seenNow { UserDefaults.standard.set(seenNow, forKey: seenKey) }
        state = .off(Self.words(for: error))
    }

    /// Looks at the computer now (a look already under way is waited for)
    func check() async {
        if let checking { return await checking.value }
        let task = Task { await look() }
        checking = task
        await task.value
        checking = nil
        checkedAt = Date()
    }

    /// The first look, before the page's first request goes to the computer
    func ready() async {
        if state == .unknown { await check() }
    }

    /// The page is loading again (its own Reload; not its first load, which opens on the copy at once, #4392): the copy
    /// brought up to the computer's first,
    /// so a reload opens the new files the page offered, not the same old page and the offer again (Nightdrive #4214;
    /// before, the copy caught up only at the start and back in front). A look under way or just made does; with the
    /// computer off, none: the page opens from the copy at once, and its requests look again.
    func fresh() async {
        if case .off = state { return }
        if checking == nil, Date().timeIntervalSince(checkedAt) < Self.freshFor { return }
        await check()
    }

    /// The page asked for the computer while it is off: look again, when the last look isn't recent
    func recheckIfDue() {
        guard case .off = state, checking == nil, Date().timeIntervalSince(checkedAt) >= Self.recheckEvery else { return }
        Task { await check() }
    }

    private func look() async {
        do {
            // New files wait in the copy: the open page offers to reload (its `web` differs from the state's)
            try await copy.sync(timeout: Self.timeout)
            heard()
        } catch WebCopy.Failure.status(404) {
            state = .old
        } catch WebCopy.Failure.mismatch {
            heard()             // it answers; a file changed meanwhile, and the next look fetches it
        } catch {
            lost(error)
        }
    }

    static func words(for error: Error) -> String {
        if case WebCopy.Failure.status(let code) = error { return WebNavigation.refusal(code) }
        if error is WebCopy.Failure { return "The computer's answer wasn't Companion's page." }
        return WebNavigation.words(for: error as NSError)
    }
}
