import WebKit

/// The page's Podcasts view and the app's player (Nightdrive #5741, protocol.md › The app, bridge 8): the page's
/// `window.nightdrive.podcasts` (SpeechBridgeScript) posts `{ op: play | pause | toggle | seek | skip | look }` here, and
/// the player's state goes back as the `nightdrive-podcasts` event on the page's window, twice a second while it plays.
/// `changed` in it says that the lists did (a sync, a download): the page asks for them again. Only the saved computer's
/// page, in its main frame, may use it, as for the recorder.
@MainActor
final class PodcastsBridge: NSObject, WKScriptMessageHandler {
    static let handlerName = "nightdrivePodcasts"

    let machine: URL
    private weak var web: WKWebView?
    private let player = PodcastPlayer.shared

    init(machine: URL) {
        self.machine = machine
        super.init()
    }

    func install(in config: WKWebViewConfiguration) {
        config.userContentController.add(self, name: Self.handlerName)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.belongs(to: machine),
              let body = message.body as? [String: Any], let op = body["op"] as? String else { return }
        web = message.webView
        if DemoSnapshot.isDemo(machine) {
            // The demo's episodes have no sound, and the player's are the user's own (#4996)
            if op != "look" { send(["error": "This is the demo: with your own computer, it plays here."]) }
            return
        }
        // The page that spoke last hears it (a reload is a new page)
        player.changed = { [weak self] in self?.tell() }
        player.trouble = { [weak self] why in self?.tell(["error": why]) }
        PodcastDownloads.shared.changed = { [weak self] in self?.tell(["changed": true]) }
        PodcastDownloads.shared.trouble = { [weak self] why in self?.tell(["error": "It didn't download: \(why)"]) }
        PodcastsAPI.changed = { [weak self] in self?.tell(["changed": true]) }
        switch op {
        case "play": if let ep = body["id"] as? String, PodcastsMerge.isEpisode(ep) { player.play(ep) }
        case "resume": player.resume()
        case "pause": player.pause()
        case "toggle": player.toggle()
        case "seek": if let to = PodcastsMerge.number(body["to"]) { player.seek(to: to) }
        case "skip": if let by = (body["by"] as? NSNumber)?.doubleValue, abs(by) <= 600 { player.skip(by: by) }
        case "look": tell()
        default: break
        }
    }

    private func tell(_ more: [String: Any] = [:]) {
        send(["id": player.id, "playing": player.playing, "loading": player.loading,
              "at": (player.position * 10).rounded() / 10, "length": player.duration.rounded()].merging(more) { _, m in m })
    }

    private func send(_ detail: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: detail),
              let json = String(data: data, encoding: .utf8) else { return }
        web?.evaluateJavaScript("dispatchEvent(new CustomEvent('nightdrive-podcasts', { detail: \(json) }))",
                                completionHandler: nil)
    }
}
