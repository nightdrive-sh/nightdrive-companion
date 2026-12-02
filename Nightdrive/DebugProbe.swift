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

    /// tools/web-sim.sh's (`-webprobe YES`, #4071): where the page came from and what it shows, a few seconds after it
    /// loads: the computer's parts dimmed or not, their note, the reload offer, app.css's `--probe` (the test's changed
    /// file), and a POST's answer (its body reached the computer: Away on)
    private static let webScript = """
    // A POST with a body through the app (AppScheme → the computer): the demo's Away switch, on
    let posted = "";
    setTimeout(() => fetch("/api/presence", { method: "POST", body: JSON.stringify({ away: true }),
                                              headers: { "Content-Type": "application/json", "X-Companion": "1" } })
      .then(r => { posted = String(r.status); }, e => { posted = String(e); }), 3000);
    setTimeout(() => {
      const say = data => window.webkit.messageHandlers.probe.postMessage(JSON.stringify({ what: "web", ...data }));
      say({ url: location.href, off: document.body.classList.contains("machine-off"),
            note: document.querySelector(".sessions")?.dataset.off || "",
            reload: !!document.querySelector(".update"), tiles: document.querySelectorAll(".tile").length,
            posted, away: !!document.querySelector(".presence.away"),
            probe: getComputedStyle(document.documentElement).getPropertyValue("--probe").trim() });
    }, 9000);
    """

    static func install(in config: WKWebViewConfiguration) {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "probe") || defaults.bool(forKey: "webprobe") else { return }
        config.userContentController.add(Reporter(), name: "probe")
        config.userContentController.addUserScript(
            WKUserScript(source: defaults.bool(forKey: "probe") ? script : webScript, injectionTime: .atDocumentEnd,
                         forMainFrameOnly: true))
    }

    private final class Reporter: NSObject, WKScriptMessageHandler {
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            NSLog("probe: %@", String(describing: message.body))
        }
    }
}
#endif
