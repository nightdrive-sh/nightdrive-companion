#if DEBUG
import Foundation
import WebKit

/// A debug build's check of what the page gets in the web view, for tools/sim.sh: launched with `-probe YES`, the page
/// reports whether it has speech recognition and the microphone API, navigator.standalone (web/swipe.js reads it), and
/// what happens when it starts listening. Each report is an NSLog line starting "probe:", which the simulator's log shows.
@MainActor
enum DebugProbe {
    private static let script = """
    (() => {
      const say = (what, data) => window.webkit.messageHandlers.probe.postMessage(JSON.stringify({ what, ...data }));
      // The app's bridge first, as web/speech.js takes it (SpeechBridgeScript)
      const SR = window.nightdrive?.SpeechRecognition || window.SpeechRecognition || window.webkitSpeechRecognition;
      say("page", { speech: typeof SR, bridge: window.nightdrive ? `${window.nightdrive.app} ${window.nightdrive.version}` : "none",
                    mediaDevices: !!navigator.mediaDevices, standalone: String(navigator.standalone) });
      if (navigator.permissions) {
        navigator.permissions.query({ name: "microphone" })
          .then(p => say("permission", { microphone: p.state }), e => say("permission", { error: String(e) }));
      }
      if (SR) {
        try {
          const r = new SR();
          r.lang = "fi-FI";
          r.interimResults = true;
          r.onstart = () => { say("speech", { event: "start" }); setTimeout(() => r.stop(), 1500); };
          r.onresult = e => say("speech", { event: "result", text: e.results[0][0].transcript, final: e.results[0].isFinal });
          r.onerror = e => say("speech", { event: "error", error: e.error });
          r.onend = () => say("speech", { event: "end" });
          r.start();
        } catch (e) { say("speech", { event: "throw", error: String(e) }); }
      }
      navigator.mediaDevices?.getUserMedia({ audio: true })
        .then(s => { say("getUserMedia", { ok: true }); s.getTracks().forEach(t => t.stop()); },
              e => say("getUserMedia", { ok: false, error: e.name }));
    })();
    """

    static func install(in config: WKWebViewConfiguration) {
        guard UserDefaults.standard.bool(forKey: "probe") else { return }
        config.userContentController.add(Reporter(), name: "probe")
        config.userContentController.addUserScript(
            WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }

    private final class Reporter: NSObject, WKScriptMessageHandler {
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            NSLog("probe: %@", String(describing: message.body))
        }
    }
}
#endif
