import Speech
import UIKit
import WebKit

/// The bridge between the page's hold-to-talk buttons and Dictation: the page's `window.nightdrive.SpeechRecognition`
/// (SpeechBridgeScript) posts start, stop and abort here, and gets back what is heard as events. Only the saved
/// computer's page may use it, as only it gets the microphone (MicrophonePermission).
/// A start with `remote` is the computer's dictation key, not a button held here (#3173): RemoteMicrophone shows its
/// banner while that one listens, and the page's `microphone` op says whether the computer wants this device at all.
@MainActor
final class SpeechBridge: NSObject, WKScriptMessageHandler {
    static let handlerName = "nightdriveSpeech"

    let machine: URL
    let remote: RemoteMicrophone
    /// The page's `settings()` (bridge 3): the app's computers and Hub
    var settings: () -> Void
    /// The page's `desktop()` (bridge 5): the computer's screen (DesktopView)
    var desktop: () -> Void = {}
    private let dictation = Dictation()
    private var current = 0             // the page's id of the listening Dictation has now
    private weak var web: WKWebView?

    init(machine: URL, remote: RemoteMicrophone, settings: @escaping () -> Void) {
        self.machine = machine
        self.remote = remote
        self.settings = settings
        super.init()
        // In the background the microphone stops; the words so far are sent rather than lost
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.dictation.stop() }
        }
    }

    /// Puts the page's side in the page (before its scripts run) and takes its messages
    func install(in config: WKWebViewConfiguration) {
        config.userContentController.addUserScript(
            WKUserScript(source: SpeechBridgeScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController.add(self, name: Self.handlerName)
        // iOS asks for speech recognition here, once, rather than in the middle of the first held button
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            Task { _ = await Dictation.authorize() }
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.belongs(to: machine),
              let body = message.body as? [String: Any],
              let id = body["id"] as? Int, let op = body["op"] as? String else { return }
        web = message.webView
        switch op {
        case "start":
            // A start while another listens: that one ends first (its end event), as the browser's would
            current = id
            let forComputer = body["remote"] as? Bool == true
            dictation.start(lang: body["lang"] as? String ?? "") { [weak self] event in
                guard let self else { return }
                if forComputer, case .started = event { remote.started(id) }
                if case .ended = event { remote.ended(id) }
                send(event, id: id)
            }
        case "stop" where id == current:
            dictation.stop()
        case "abort" where id == current:
            dictation.abort()
        case "microphone":
            remote.wanted = body["wanted"] as? Bool == true
        case "awake":
            ScreenAwake.page = body["on"] as? Bool == true
        case "settings":
            settings()
        case "desktop":
            desktop()
        default:
            break
        }
    }

    private func send(_ event: Dictation.Event, id: Int) {
        var payload: [String: Any] = ["id": id]
        switch event {
        case .started:
            payload["type"] = "start"
        case let .heard(text, final: final):
            payload["type"] = "result"
            payload["text"] = text
            payload["final"] = final
        case let .failed(error):
            payload["type"] = "error"
            payload["error"] = error
        case .ended:
            payload["type"] = "end"
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        web?.evaluateJavaScript("window.nightdrive?._speech(\(json))", completionHandler: nil)
    }
}
