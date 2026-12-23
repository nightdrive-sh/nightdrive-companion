import Foundation

/// Podcasts' settings on this device: how far the skips go and whether Up Next is downloaded by itself. The computers'
/// (podcasts.json) go between them with their other settings, which the app doesn't have.
@MainActor
enum PodcastSettings {
    static let backs = [5, 10, 15, 30], ons = [10, 15, 30, 45, 60]       // seconds: what the lock screen has a sign for

    private static func number(_ key: String, _ allowed: [Int], _ usual: Int) -> Int {
        let n = UserDefaults.standard.integer(forKey: key)
        return allowed.contains(n) ? n : usual
    }

    static var back: Int { number("podcasts.back", backs, 15) }
    static var on: Int { number("podcasts.on", ons, 30) }
    static var downloads: Bool { UserDefaults.standard.object(forKey: "podcasts.downloads") as? Bool ?? true }

    static var json: [String: Any] { ["back": back, "on": on, "downloads": downloads, "backs": backs, "ons": ons] }

    static func set(_ fields: [String: Any]) {
        if let n = fields["back"] as? Int, backs.contains(n) { UserDefaults.standard.set(n, forKey: "podcasts.back") }
        if let n = fields["on"] as? Int, ons.contains(n) { UserDefaults.standard.set(n, forKey: "podcasts.on") }
        if let on = PodcastsMerge.bool(fields["downloads"]) { UserDefaults.standard.set(on, forKey: "podcasts.downloads") }
    }
}
