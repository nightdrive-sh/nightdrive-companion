#if DEBUG
import WebKit

/// tools/top-sim.sh's (`-topprobe YES`, Nightdrive #5971): TopTapUITests' side in the page. For each scene it opens a view
/// of the page's own, scrolls its boxes down and says so in a label on the screen (`top ready NAME X`, X where the tap
/// goes across), which the test finds and taps the status bar at; then, a moment after, where the boxes are
/// (`top done NAME x=… boxes=… presses=… sheet=… draft=…`).
@MainActor
enum DebugTopProbe {
    private static let script = """
    (async () => {
      const wait = ms => new Promise(r => setTimeout(r, ms)), $ = s => document.querySelector(s);
      const till = async s => { for (let i = 0; i < 100 && !$(s); i++) await wait(100); await wait(900); };
      const label = document.createElement("div");
      label.style.cssText = "position:fixed;left:8px;bottom:2px;z-index:99;font-size:11px;color:#fff;background:#000;pointer-events:none";
      const mod = p => import(new URL(p, location.href).href);
      const phone = matchMedia("(max-width: 600px)").matches;
      let got, presses = 0;
      addEventListener("nightdrive-top", e => got?.(e.detail.x));
      addEventListener("click", () => presses++, true);
      const scene = async (name, sels, at = null) => {
        for (const s of sels) $(s).scrollTop = 350;
        await wait(300);
        const r = at && $(at).getBoundingClientRect();
        presses = 0;
        const tapped = new Promise(r => { got = r; setTimeout(() => r("none"), 20000); });
        label.textContent = `top ready ${name} ${Math.round(r ? r.left + r.width / 2 : 60)}`;
        const x = await tapped;
        await wait(900);
        const t = $(".sheet textarea");
        label.textContent = `top done ${name} x=${x} boxes=${sels.map(s => $(s) ? Math.round($(s).scrollTop) : "gone").join(",")} `
          + `presses=${presses} sheet=${$(".sheet") ? "open" : "none"} draft=${t ? t.value.length + ":" + t.selectionStart + "-" + t.selectionEnd : ""}`;
        await wait(2500);
      };
      // The demo's lists are short: each made longer than the screen
      const long = document.createElement("style");
      long.textContent = ".irows::after, .nrows::after, .nbody::after, section.home::after { content: ''; display: block; flex: none; height: 2000px; }";
      await till("section.home .tk-row");
      document.head.append(long);
      document.body.append(label);
      await wait(2000);
      await scene("home", ["section.home"]);
      $('[data-app="inbox"]').click();
      await till(".irow");
      await scene("list", [".irows"]);
      const { sheet } = await mod("/api.js");
      const s = sheet('<p>A sheet</p><textarea>a draft of mine</textarea>' + "<p>More of it</p>".repeat(80));
      s.el.querySelector("textarea").setSelectionRange(2, 7);
      await scene("sheet", [".sheet", ".irows"]);
      s.close();
      $("body > .detail").dispatchEvent(new CustomEvent("leave"));
      await wait(1200);
      if (!phone) {
        $('[data-app="notes"]').click();
        await till(".nrow");
        $(".nrow").click();
        await till(".nbody");
        await scene("left", [".nrows", ".nbody"], ".nrows");
        await scene("right", [".nrows", ".nbody"], ".nbody");
      }
      label.textContent = "top end";
    })();
    """

    static func install(in config: WKWebViewConfiguration) {
        guard UserDefaults.standard.bool(forKey: "topprobe") else { return }
        config.userContentController.addUserScript(
            WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }
}
#endif
