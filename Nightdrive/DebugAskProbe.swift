#if DEBUG
import Foundation
import WebKit

/// tools/ask-sim.sh's look at the home's Ask Claude tile and its view (`-askprobe YES`, Nightdrive #4422: the Hub's
/// Ask Claude with the computer off), in a debug build. The steps of `-ask.do`, separated by `|`, are done once, as a
/// person would: `open` (the tile tapped), `ask:WORDS` (Write, the words, Send). Every 1.5 s an NSLog line
/// "probe: …" says whether the computer is off, whether the tile is dimmed and its line, the page's `hub-ask` mark, the
/// view's Hub line, its entries (yours and Claude's answers), a toast and any error.
@MainActor
enum DebugAskProbe {
    private static func script(_ steps: [String]) -> String {
        let todo = (try? JSONSerialization.data(withJSONObject: steps)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return """
        (() => {
          const say = d => window.webkit.messageHandlers.probe.postMessage(JSON.stringify({ what: "ask", ...d }));
          const wait = ms => new Promise(r => setTimeout(r, ms));
          const errors = [];
          window.addEventListener("error", e => errors.push(String(e.message)));
          window.addEventListener("unhandledrejection", e => errors.push(String(e.reason)));
          const tile = () => document.querySelector('.tile[data-tile="ask"]');
          (async () => {
            for (let i = 0; i < 80 && !tile(); i++) await wait(250);
            await wait(3000);       // the computer found off and the Hub asked
            for (const step of \(todo)) {
              const at = step.indexOf(":"), op = at < 0 ? step : step.slice(0, at), arg = at < 0 ? "" : step.slice(at + 1);
              if (op === "open") tile()?.click();
              if (op === "ask") {
                document.querySelector('.askview [data-ask="write"]')?.click();
                await wait(400);
                const area = document.querySelector(".askview .wbar textarea");
                if (area) { area.value = arg; area.dispatchEvent(new Event("input", { bubbles: true })); }
                document.querySelector(".askview .wbar .go")?.click();
              }
              await wait(1500);
              say({ step });
            }
          })();
          setInterval(() => {
            const t = tile(), off = document.body.classList.contains("machine-off");
            // dimmed as off.css dims it: a tile that needs the computer, with the computer off
            say({ off, hub: document.body.classList.contains("hub-ask"),
                  tile: t ? (off && t.classList.contains("needs-computer") ? "dimmed" : "lit") : "none",
                  line: t?.querySelector(".tile-state")?.textContent || "",
                  view: !!document.querySelector(".askview"),
                  hubLine: document.querySelector(".askview .ask-hub")?.textContent || "",
                  you: [...document.querySelectorAll(".askview .msg.you")].map(e => e.textContent),
                  answers: [...document.querySelectorAll(".askview .msg.claude")].map(e => e.textContent.trim().slice(0, 100)),
                  toast: document.querySelector(".toast")?.textContent || "", errors });
          }, 1500);
        })();
        """
    }

    /// Whether it took the page (`-askprobe YES`): then no other probe is installed
    static func install(in config: WKWebViewConfiguration, reporter: any WKScriptMessageHandler) -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "askprobe") else { return false }
        config.userContentController.add(reporter, name: "probe")
        let steps = (defaults.string(forKey: "ask.do") ?? "").split(separator: "|").map(String.init)
        config.userContentController.addUserScript(
            WKUserScript(source: script(steps), injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        return true
    }
}
#endif
