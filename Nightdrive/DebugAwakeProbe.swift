#if DEBUG
import UIKit
import WebKit

/// tools/awake-sim.sh's (`-awakeprobe YES`, Nightdrive #5731): what keeps the screen on in the app's own page. The page
/// tries the browser's Wake Lock, the bridge's `awake` and then Studio's Control, which uses it, and each step is logged with the app's idle timer as it
/// is a moment after.
@MainActor
enum DebugAwakeProbe {
    private static let script = """
    (async () => {
      const say = (step, more = {}) => window.webkit.messageHandlers.awakeprobe.postMessage({ step, ...more });
      const wait = ms => new Promise(r => setTimeout(r, ms));
      if (sessionStorage.awakeprobe) { await wait(2000); return say("reloaded"); }
      sessionStorage.awakeprobe = "1";
      await wait(2500);
      say("start", { secure: isSecureContext, has: "wakeLock" in navigator, version: window.nightdrive?.version });
      await wait(1000);
      let lock = null, why = "";
      try { lock = await navigator.wakeLock.request("screen"); } catch (e) { why = String(e); }
      say("lock", { got: !!lock, why });
      await wait(1000);
      await lock?.release();
      say("lock-off");
      await wait(1000);
      window.nightdrive.awake(true);
      say("bridge");
      await wait(1000);
      window.nightdrive.awake(false);
      say("bridge-off");
      await wait(1000);
      // Studio's Control itself, with the demo's song
      const click = async sel => { for (let i = 0; i < 40 && !document.querySelector(sel); i++) await wait(100); document.querySelector(sel)?.click(); };
      await click('[data-tile="studio"]');
      await click(".studio [data-control]");
      await wait(1500);
      say("control", { song: document.querySelector(".sc-name")?.textContent || "none" });
      await wait(1000);
      history.back();
      await wait(500);
      say("control-left");
      await wait(1000);
      window.nightdrive.awake(true);
      await wait(500);
      location.reload();
    })();
    """

    static func install(in config: WKWebViewConfiguration) {
        guard UserDefaults.standard.bool(forKey: "awakeprobe") else { return }
        config.userContentController.add(Reporter(), name: "awakeprobe")
        config.userContentController.addUserScript(
            WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }

    private final class Reporter: NSObject, WKScriptMessageHandler {
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let body = message.body as? [String: Any] ?? [:]
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                let words = body.keys.sorted().map { "\($0)=\(body[$0] ?? "")" }.joined(separator: " ")
                NSLog("awake: %@ idleTimerDisabled=%@", words, UIApplication.shared.isIdleTimerDisabled ? "yes" : "no")
            }
        }
    }
}
#endif
