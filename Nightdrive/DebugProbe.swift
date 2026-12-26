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
            reload: !!document.querySelector(".update:not([hidden])"), tiles: document.querySelectorAll(".tile").length,
            posted, away: !!document.querySelector(".presence.away"),
            probe: getComputedStyle(document.documentElement).getPropertyValue("--probe").trim() });
    }, 9000);
    """

    /// tools/tasks-sim.sh's (`-tasksprobe YES`, Nightdrive #3401): the Tasks tab's rows and its sync line every 1.5 s,
    /// and the steps of `-tasks.do` done once through the view's own buttons, as a person would: `view:ID` (a project),
    /// `add:TITLE` (the sheet's Add), `done:TITLE` (a ready row's Done, else the page's), `open:TITLE` (the task's page, Nightdrive #4199),
    /// `pane:N` (its Note | Claude switch), `undone:TITLE` (done and taken back by the edit's own undo, #6034), `undo:ID`
    /// (another's undo, which goes on to the computer), separated by `|`; the page's title, its conversation's lines, whether it
    /// has its field and its off line are said with the rows
    private static func tasksScript(_ steps: [String]) -> String {
        let todo = (try? JSONSerialization.data(withJSONObject: steps)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return """
        (() => {
          const say = d => window.webkit.messageHandlers.probe.postMessage(JSON.stringify({ what: "tasks", ...d }));
          const wait = ms => new Promise(r => setTimeout(r, ms));
          const errors = [];
          window.addEventListener("error", e => errors.push(String(e.message)));
          window.addEventListener("unhandledrejection", e => errors.push(String(e.reason)));
          setTimeout(() => fetch("/api/tasks").then(r => r.text().then(t => say({ fetched: r.status, body: t.slice(0, 160) })),
                                                     e => say({ fetched: String(e) })), 4000);
          // the computer's part of a task's page (Nightdrive #4199): passed on to it, never the app's
          for (const path of ["/api/tasks/live", "/api/tasks/4101/thread"])
            setTimeout(() => fetch(path).then(r => r.text().then(t => say({ asked: path, status: r.status, body: t.slice(0, 120) })),
                                              e => say({ asked: path, status: String(e) })), 6000);
          const row = t => [...document.querySelectorAll(".tk-row")].find(r => r.querySelector(".tk-title").textContent === t);
          (async () => {
            // tasks.js has made its view (the apps' frame, Nightdrive #4367) once .tk-app is there, and the home its tile
            const tile = () => document.querySelector('.tile[data-app="tasks"]');
            for (let i = 0; i < 60 && !(document.querySelector(".tk-app") && tile()); i++) await wait(250);
            tile()?.click();
            for (const step of \(todo)) {
              const at = step.indexOf(":"), op = step.slice(0, at), arg = step.slice(at + 1);
              if (op === "view") {
                // a project's row comes with the view's first answer, after Needs you's and Today's
                const side = () => document.querySelector(`.tk-app .tk-view[data-view="${arg}"]`);
                for (let i = 0; i < 120 && !side(); i++) await wait(250);
                side()?.click();
              }
              if (op === "add") {
                document.querySelector(".tk-add").click();
                await wait(400);
                // the New task sheet (Nightdrive #5387)
                const title = document.querySelector(".tk-new .tk-new-title");
                title.value = arg;
                title.dispatchEvent(new Event("input", { bubbles: true }));
                document.querySelector(".tk-new .yes").click();
              }
              // A row's mark opens its page since Nightdrive #4236: a ready row's own Done, else the page's
              if (op === "done") {
                const quick = row(arg)?.querySelector(".tk-done");
                if (quick) quick.click();
                else {
                  row(arg)?.querySelector(".tk-title").click();
                  for (let i = 0; i < 20 && !document.querySelector(".tk-app.paged .tp-done"); i++) await wait(150);
                  document.querySelector(".tk-app.paged .tp-done")?.click();
                  await wait(600);
                  document.querySelector(".tk-app.paged .tp-back")?.click();
                }
              }
              const post = (path, body) => fetch(path, { method: "POST", body: JSON.stringify(body),
                headers: { "Content-Type": "application/json", "X-Companion": "1" } }).then(async r => ({ status: r.status, ...await r.json() }));
              if (op === "undone") {
                const uid = (await (await fetch("/api/tasks")).json()).tasks.find(t => t.title === arg)?.uid;
                const done = await post("/api/tasks/edit", { uid, done: true });
                const back = await post("/api/tasks/undo", { sids: done.undo });
                const now = (await (await fetch("/api/tasks")).json()).tasks.find(t => t.uid === uid);
                say({ undone: back.status, was: done.task?.done, left: done.task?.waiting, done: now.done, waiting: now.waiting });
              }
              if (op === "undo") say({ passed: arg, status: (await post("/api/tasks/undo", { sids: [arg] })).status });
              if (op === "open") row(arg)?.querySelector(".tk-title").click();
              if (op === "pane") document.querySelector(`.tp-segs [data-pane="${arg}"]`)?.click();
              await wait(1200);
              say({ step });
            }
          })();
          setInterval(() => say({ view: !!document.querySelector(".tk-app"), errors, sync: document.querySelector(".tk-app .af-count")?.textContent || "",
            rows: [...document.querySelectorAll(".tk-row")].map(r => ({ t: r.querySelector(".tk-title").textContent,
              n: r.querySelector(".tk-num")?.textContent || "new", d: r.classList.contains("done") })),
            page: document.querySelector(".tk-app.paged .tp-title")?.textContent || "",
            msgs: document.querySelectorAll(".tk-app.paged .tt-log .msg").length,
            field: !!document.querySelector(".tk-app.paged .tk-page .wrow:not([hidden])"),
            off: document.querySelector(".tk-app.paged .tt-off:not([hidden])")?.textContent || "",
            buttons: [...document.querySelectorAll(".tk-app.paged .tp-btns .pill")].map(b => b.getAttribute("aria-label") + (b.classList.contains("off") ? " (off)" : "")).join(",") }), 1500);
        })();
        """
    }

    /// tools/snapshot-sim.sh's (`-snapprobe YES`, Nightdrive #4073): the sessions' snapshot every 1.5 s, as the page
    /// shows it while the computer is off (its note and tiles); once it shows, Sessions' tile is tapped on the home
    /// (#4189) and then a Tasks run's tile, and which view is open, the task's page's title and the line under it (its
    /// number, #4192) say where the tap took it
    private static let snapScript = """
    (() => {
      const say = d => window.webkit.messageHandlers.probe.postMessage(JSON.stringify({ what: "snap", ...d }));
      let tapped = null, seen = 0;
      window.addEventListener("nightdrive:open-task", e => { tapped = e.detail.number; });
      setInterval(() => {
        const body = document.body.classList, box = document.querySelector(".snap");
        const run = box?.querySelector("[data-task]");
        if (run && !box.hidden && tapped === null) {
          if (body.contains("at-home")) document.querySelector('.tile[data-app="sessions"]')?.click();
          else if (body.contains("app-sessions")) {
            seen ||= Date.now();      // left on screen a while first, for the test's picture of it
            if (Date.now() - seen > 8000) run.click();
          }
        }
        const page = document.querySelector(".tk-app.paged .tk-page");
        say({ off: body.contains("machine-off"), shown: !!box && !box.hidden,
              live: document.querySelectorAll(".sessions .tile:not(.new)").length,
              app: ["sessions", "tasks"].find(a => body.contains(`app-${a}`)) || "home",
              page: page?.querySelector(".tp-title")?.textContent || "",
              meta: page?.querySelector(".tp-meta")?.textContent.replace(/\\s+/g, " ").trim() || "",
              note: box?.querySelector(".snap-note")?.textContent.replace(/\\s+/g, " ").trim() || "", tapped,
              tiles: [...(box?.querySelectorAll(".tile") || [])].map(t => ({
                name: t.querySelector(".name")?.textContent || "",
                text: (t.querySelector(".say, .code")?.textContent || "").replace(/\\s+/g, " ").trim().slice(0, 80),
                buttons: t.querySelectorAll("button").length })) });
      }, 1500);
    })();
    """

    static func install(in config: WKWebViewConfiguration) {
        let defaults = UserDefaults.standard
        if DebugNotesProbe.install(in: config, reporter: Reporter()) { return }
        if DebugInboxProbe.install(in: config, reporter: Reporter()) { return }
        if DebugAskProbe.install(in: config, reporter: Reporter()) { return }
        if defaults.bool(forKey: "snapprobe") {
            config.userContentController.add(Reporter(), name: "probe")
            config.userContentController.addUserScript(
                WKUserScript(source: snapScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
            return
        }
        if defaults.bool(forKey: "tasksprobe") {
            config.userContentController.add(Reporter(), name: "probe")
            let steps = (defaults.string(forKey: "tasks.do") ?? "").split(separator: "|").map(String.init)
            config.userContentController.addUserScript(
                WKUserScript(source: tasksScript(steps), injectionTime: .atDocumentEnd, forMainFrameOnly: true))
            return
        }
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
