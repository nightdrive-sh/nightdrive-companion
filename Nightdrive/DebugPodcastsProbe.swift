#if DEBUG
import UIKit

/// tools/podcasts-sim.sh's handle on Podcasts (#5741), in a debug build: `-podprobe STEPS` does STEPS at launch,
/// separated by `|`: `act:JSON` (a POST of the page's to /api/podcasts/act, `{title}` in it an episode's id), `play:TITLE`,
/// `pause`, `resume`, `seek:S`, `skip:S`, `here:TITLE` (waits for its download), `known:TITLE` (waits for the episode to
/// come through the Hub), `wait:S`. After that the state each second. The lines go to Library/Caches/podprobe.log in the
/// app's container, which the script reads at once: the simulator's log is slow to ask.
@MainActor
enum DebugPodcastsProbe {
    private static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("podprobe.log")
    private static var trouble = ""

    static func run() async {
        guard let steps = UserDefaults.standard.string(forKey: "podprobe") else { return }
        try? Data().write(to: file)
        let player = PodcastPlayer.shared
        player.trouble = { trouble = $0; say("trouble \($0)") }
        PodcastDownloads.shared.trouble = { trouble = $0; say("trouble \($0)") }
        Task { while true { state(); try? await Task.sleep(for: .seconds(1)) } }
        for step in steps.split(separator: "|").map(String.init) {
            let op = step.prefix { $0 != ":" }, arg = String(step.dropFirst(op.count + 1))
            switch op {
            case "act":
                var body = arg
                for (title, id) in episodes() { body = body.replacingOccurrences(of: "{\(title)}", with: id) }
                let a = await PodcastsAPI.answer(method: "POST", path: "/api/podcasts/act", query: nil, body: Data(body.utf8))
                say("act \(a.status) \(String(decoding: a.body, as: UTF8.self))")
            case "known": await until { episodes()[arg] != nil }
            case "play": player.play(episodes()[arg] ?? "")
            case "pause": player.pause()
            case "resume": player.resume()
            case "seek": player.seek(to: Double(arg) ?? 0)
            case "skip": player.skip(by: Double(arg) ?? 0)
            case "here": await until { episodes()[arg].flatMap(PodcastDownloads.shared.file) != nil }
            case "wait": try? await Task.sleep(for: .seconds(Double(arg) ?? 1))
            default: say("unknown step")
            }
            say("did \(op) \(arg.prefix(60))")
        }
        say("done")
    }

    private static func until(_ ready: () -> Bool) async {
        for _ in 0..<150 where !ready() { try? await Task.sleep(for: .milliseconds(200)) }
    }

    /// {title: id} of the episodes known here
    private static func episodes() -> [String: String] {
        let v = PodcastsAPI.copy.view(), rows = (v["new"] as? [PodcastsCopy.JSON] ?? []) + (v["queue"] as? [PodcastsCopy.JSON] ?? [])
        return rows.reduce(into: [:]) { $0[$1["title"] as? String ?? ""] = PodcastsMerge.id($1) }
    }

    private static func state() {
        let p = PodcastPlayer.shared, copy = PodcastsAPI.copy
        let app = UIApplication.shared.applicationState == .background ? "back" : "front"
        say("state \(app) \(p.playing ? p.loading ? "loading" : "playing" : "paused") \"\(p.episode?["title"] as? String ?? "")\" "
            + "at=\(Int(p.position)) length=\(Int(p.duration)) queue=\(copy.queue.map { $0["title"] as? String ?? "" }) "
            + "have=\(PodcastDownloads.shared.have.count) coming=\(PodcastDownloads.shared.coming.count) reach=\(PodcastNet.reach)")
    }

    private static func say(_ line: String) {
        guard let h = try? FileHandle(forWritingTo: file) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: Data((line + "\n").utf8))
    }
}
#endif
