#if DEBUG
import Foundation
import WebKit

/// tools/notes-sim.sh's look at the page's Notes view (`-notesprobe YES`, Nightdrive #4074), in a debug build: the
/// home's Notes card is tapped, then the steps of `-notes.do` are done once through the view's own buttons, as a
/// person would, separated by `|`: `open:TITLE` (the row's title), `append:TEXT` (Edit, TEXT added at the end, Done),
/// `new:TEXT` (New, TEXT written, Done); `\n` in TEXT is a line break. Every 1.5 s an NSLog line "notesprobe: …" says
/// the rows' titles, the open note's title and text, the sync line and any error.
@MainActor
enum DebugNotesProbe {
    private static func script(_ steps: [String]) -> String {
        let todo = (try? JSONSerialization.data(withJSONObject: steps)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return """
        (() => {
          const say = d => window.webkit.messageHandlers.probe.postMessage(JSON.stringify({ what: "notes", ...d }));
          const wait = ms => new Promise(r => setTimeout(r, ms));
          const errors = [];
          window.addEventListener("error", e => errors.push(String(e.message)));
          window.addEventListener("unhandledrejection", e => errors.push(String(e.reason)));
          const row = t => [...document.querySelectorAll(".nrow")].find(r => r.querySelector(".ntitle").textContent === t);
          const type = (ta, text) => { ta.value = text; ta.dispatchEvent(new Event("input", { bubbles: true })); };
          (async () => {
            for (let i = 0; i < 60 && !document.querySelector('.app-card[data-app="notes"]'); i++) await wait(250);
            document.querySelector('.app-card[data-app="notes"]')?.click();
            for (let i = 0; i < 120 && !document.querySelector(".nrow"); i++) await wait(250);
            for (const step of \(todo)) {
              const at = step.indexOf(":"), op = step.slice(0, at), arg = step.slice(at + 1).replace(/\\\\n/g, "\\n");
              if (op === "open") { row(arg)?.querySelector(".ntitle").click(); await wait(1500); }
              if (op === "append" || op === "new") {
                document.querySelector(op === "new" ? ".nnew" : ".nedit")?.click();
                await wait(600);
                const ta = document.querySelector(".ntext");
                if (ta) type(ta, op === "new" ? arg : ta.value + arg);
                await wait(2500);
                document.querySelector(".nedit")?.click();
                await wait(2000);
              }
              say({ step });
            }
          })();
          setInterval(() => say({ view: !!document.querySelector(".detail.notes"), errors,
            sync: document.querySelector(".notes .nsync")?.textContent || "",
            rows: [...document.querySelectorAll(".nrow .ntitle")].map(t => t.textContent),
            note: document.querySelector(".nhead .who b")?.textContent || "",
            text: (document.querySelector(".nmd")?.textContent || "").replace(/\\s+/g, " ").trim().slice(0, 160),
            state: document.querySelector(".nstate")?.textContent || "" }), 1500);
        })();
        """
    }

    /// Whether it took the page (`-notesprobe YES`): then no other probe is installed
    static func install(in config: WKWebViewConfiguration, reporter: any WKScriptMessageHandler) -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "notesprobe") else { return false }
        config.userContentController.add(reporter, name: "probe")
        let steps = (defaults.string(forKey: "notes.do") ?? "").split(separator: "|").map(String.init)
        config.userContentController.addUserScript(
            WKUserScript(source: script(steps), injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        return true
    }
}
#endif
