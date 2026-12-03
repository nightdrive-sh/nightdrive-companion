#if DEBUG
import Foundation
import WebKit

/// tools/inbox-sim.sh's look at the page's Inbox view (`-inboxprobe YES`, Nightdrive #4234: the copy of #4246 and
/// #4262 tried with the page), in a debug build: the home's Inbox card is tapped, then the steps of `-inbox.do` are
/// done once through the view's own buttons, as a person would, separated by `|`: `open:TITLE` (the row), `do:WHAT`
/// (the open message's read, unread, archive or unarchive button), `scope:KEY` (inbox, unread or archive in the
/// sidebar), `search:WORDS` (typed in the search field, then Enter). Every 1.5 s an NSLog line "probe: …" says the
/// rows (title, unread), the list's scope, the header's count, the open message's title and text, and any error.
@MainActor
enum DebugInboxProbe {
    private static func script(_ steps: [String]) -> String {
        let todo = (try? JSONSerialization.data(withJSONObject: steps)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return """
        (() => {
          const say = d => window.webkit.messageHandlers.probe.postMessage(JSON.stringify({ what: "inbox", ...d }));
          const wait = ms => new Promise(r => setTimeout(r, ms));
          const errors = [];
          window.addEventListener("error", e => errors.push(String(e.message)));
          window.addEventListener("unhandledrejection", e => errors.push(String(e.reason)));
          const row = t => [...document.querySelectorAll(".inbox .irow")].find(r => r.querySelector(".ititle").textContent === t);
          (async () => {
            for (let i = 0; i < 60 && !document.querySelector('.app-card[data-app="inbox"]'); i++) await wait(250);
            document.querySelector('.app-card[data-app="inbox"]')?.click();
            for (let i = 0; i < 120 && !document.querySelector(".inbox .irow"); i++) await wait(250);
            for (const step of \(todo)) {
              const at = step.indexOf(":"), op = step.slice(0, at), arg = step.slice(at + 1);
              if (op === "open") row(arg)?.click();
              if (op === "do") document.querySelector(`.inbox .ifoot [data-do="${arg}"]`)?.click();
              if (op === "scope") document.querySelector(`.inbox .iside [data-scope="${arg}"]`)?.click();
              if (op === "search") {
                const f = document.querySelector(".inbox .isearch");
                f.value = arg;
                f.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true }));
              }
              await wait(1500);
              say({ step });
            }
          })();
          setInterval(() => say({ view: !!document.querySelector(".detail.inbox"), errors,
            scope: document.querySelector(".inbox .iscope")?.textContent || "",
            count: document.querySelector(".inbox .count")?.textContent || "",
            rows: [...document.querySelectorAll(".inbox .irow")].map(r => ({ t: r.querySelector(".ititle").textContent,
              u: r.classList.contains("unread") })),
            msg: document.querySelector(".inbox .ihead .who b")?.textContent || "",
            text: (document.querySelector(".inbox .ibody")?.textContent || "").replace(/\\s+/g, " ").trim().slice(0, 160),
            empty: document.querySelector(".inbox .irows .empty")?.textContent || "" }), 1500);
        })();
        """
    }

    /// Whether it took the page (`-inboxprobe YES`): then no other probe is installed
    static func install(in config: WKWebViewConfiguration, reporter: any WKScriptMessageHandler) -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "inboxprobe") else { return false }
        config.userContentController.add(reporter, name: "probe")
        let steps = (defaults.string(forKey: "inbox.do") ?? "").split(separator: "|").map(String.init)
        config.userContentController.addUserScript(
            WKUserScript(source: script(steps), injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        return true
    }
}
#endif
