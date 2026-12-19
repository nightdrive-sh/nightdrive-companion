import WebKit

/// The page's Recorder view and the app's recorder (Nightdrive #5511, protocol.md › The app, bridge 6): the page's
/// `window.nightdrive.recorder` (SpeechBridgeScript) posts `{ op: start | pause | resume | save | look }` here, and
/// every state of PhoneRecorder goes back as the `nightdrive-recorder` event on the page's window. Only the saved
/// computer's page, in its main frame, may use it, as for dictation.
@MainActor
final class RecorderBridge: NSObject, WKScriptMessageHandler {
    static let handlerName = "nightdriveRecorder"

    let machine: URL
    private weak var web: WKWebView?
    private let recorder = PhoneRecorder.shared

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
        // The page that spoke last hears it (a reload is a new page)
        recorder.changed = { [weak self] snap in self?.send(snap) }
        if op == "start", DemoSnapshot.isDemo(machine) {
            // The demo's computer takes nothing: a recording would go to the user's own Hub (#4996)
            var s = recorder.snapshot
            s.error = "This is the demo: with your own computer, it records here."
            return send(s)
        }
        switch op {
        case "start": Task { await recorder.start() }
        case "pause": recorder.pause()
        case "resume": recorder.resume()
        case "save": Task { await recorder.save() }
        case "look": send(recorder.snapshot)
        default: break
        }
    }

    private func send(_ s: PhoneRecorder.Snapshot) {
        let detail: [String: Any] = ["state": s.state.rawValue, "seconds": (s.seconds * 10).rounded() / 10,
                                     "level": (s.level * 100).rounded() / 100, "name": s.name, "error": s.error]
        guard let data = try? JSONSerialization.data(withJSONObject: detail),
              let json = String(data: data, encoding: .utf8) else { return }
        web?.evaluateJavaScript("dispatchEvent(new CustomEvent('nightdrive-recorder', { detail: \(json) }))",
                                completionHandler: nil)
    }
}
