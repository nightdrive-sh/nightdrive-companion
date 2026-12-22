import Foundation
import Observation

/// Where the app goes: the computers whose Companion it shows (one at a time, the chosen one) and the Hub that carries
/// Tasks, Notes and Inbox when no computer is on (Nightdrive #4061). Kept in the Keychain (Keychain): addresses on the
/// user's own tailnet aren't secrets, but the Keychain keeps them through a reinstall, and the background sync reads
/// the Hub's with the device locked. Who gets in is Tailscale's call, on each side.
@MainActor @Observable
final class Places {
    private struct Saved: Codable {
        var computers: [URL] = []
        var current: URL?
        var hub: URL?
    }

    private static let account = "places"
    /// The single address of the app's first version (UserDefaults), and the debug launch argument of tools/sim.sh
    private static let oldKey = "machine.url"
    /// A debug launch argument: the Hub's address (tools/hub-sim.sh's test Hub)
    private static let hubArg = "hub.url"

    private(set) var computers: [URL]
    private(set) var current: URL?
    private(set) var hub: URL?

    init() {
        var s = Keychain.read(Self.account).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        let defaults = UserDefaults.standard
        if let old = defaults.string(forKey: Self.oldKey), case .success(let url) = Machine.address(from: old) {
            if !s.computers.contains(url) { s.computers.append(url) }
            s.current = url
            defaults.removeObject(forKey: Self.oldKey)      // the saved one; a launch argument comes again next time
        }
        #if DEBUG
        // The simulator scripts' test Hub (-hub.url); a release build takes the Hub's address only from its screen
        if let arg = defaults.string(forKey: Self.hubArg), case .success(let url) = HubAddress.parse(arg) {
            s.hub = url
        }
        #endif
        computers = s.computers
        current = s.current.flatMap { s.computers.contains($0) ? $0 : nil } ?? s.computers.first
        hub = s.hub
        save()
    }

    /// The Hub as last saved, for a reminder's press (PushCenter): iOS may start the app in the background for it, with
    /// no scene, so with nobody to hand it the app's Places
    static var savedHub: URL? {
        Keychain.read(account).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }?.hub
    }

    /// Adds a computer (or finds it) and shows it
    func add(_ url: URL) {
        if !computers.contains(url) { computers.append(url) }
        current = url
        save()
    }

    func choose(_ url: URL) {
        guard computers.contains(url) else { return }
        current = url
        save()
    }

    func remove(_ url: URL) {
        computers.removeAll { $0 == url }
        if current == url { current = computers.first }
        save()
    }

    func setHub(_ url: URL?) {
        hub = url
        save()
    }

    /// A computer's short name: the first part of its Tailscale name ("laptop" of laptop.tailnet.ts.net)
    static func name(_ url: URL) -> String {
        if DemoSnapshot.isDemo(url) { return "Demo" }
        return url.host?.split(separator: ".").first.map(String.init) ?? url.absoluteString
    }

    private func save() {
        let s = Saved(computers: computers, current: current, hub: hub)
        if let data = try? JSONEncoder().encode(s) { Keychain.write(Self.account, data) }
    }
}
