#if DEBUG
import Darwin
import Foundation
import SwiftUI
import WebKit

/// tools/start-sim.sh's and StartUITests' look at a cold start (`-startprobe YES`, Nightdrive #4392): how long from the
/// process's start until each step, in ms: the shell's first view (`shell`), the web view asked to load (`load`), the
/// page's index answered from the copy (`index`), the page's first frame with the home's tiles drawn (`frame`, two
/// animation frames after the first `.tile`, so it is on screen) and the start's cover gone (`shown`, StartCover). One
/// "probe: start {…}" line once both are there.
@MainActor
enum DebugStartProbe {
    static var on: Bool { UserDefaults.standard.bool(forKey: "startprobe") }
    private static var marks: [String: Int] = [:]
    private static var said = false
    private static var page: [String: Any] = [:]
    /// The last line, also for the UI test (CompanionView shows it to accessibility only)
    static var line = ""

    /// The ms since the process started (the kernel's own start time, so the time before main() counts too)
    static func now() -> Int {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return -1 }
        let start = info.kp_proc.p_un.__p_starttime
        let started = Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
        return Int((Date().timeIntervalSince1970 - started) * 1000)
    }

    /// A step's time, the first time it happens
    static func mark(_ name: String) {
        guard on, marks[name] == nil else { return }
        marks[name] = now()
        if name == "main" { watch() }
        say()
    }

    /// The main thread's longest stall until the line is said (`stall`, ms, and when it ended: `stallAt`)
    private static func watch() {
        Task { @MainActor in
            var last = now()
            while !said {
                try? await Task.sleep(for: .milliseconds(5))
                let t = now()
                if t - last > (marks["stall"] ?? 0) { marks["stall"] = t - last; marks["stallAt"] = t }
                last = t
            }
        }
    }

    private static func say() {
        guard !said, marks["frame"] != nil, marks["shown"] != nil else { return }
        said = true
        let all = page.merging(marks.mapValues { $0 as Any }) { a, _ in a }
        let data = (try? JSONSerialization.data(withJSONObject: all, options: .sortedKeys)) ?? Data()
        line = String(decoding: data, as: UTF8.self)
        NSLog("probe: start %@", line)
        NotificationCenter.default.post(name: .startProbe, object: nil)
    }

    private static let script = """
    (() => {
      const say = d => window.webkit.messageHandlers.startprobe.postMessage(JSON.stringify(d));
      const look = () => {
        const tiles = document.querySelectorAll(".home .tile").length;
        if (!tiles) return requestAnimationFrame(look);
        requestAnimationFrame(() => requestAnimationFrame(() => say({ tiles, off: document.body.classList.contains("machine-off") })));
      };
      requestAnimationFrame(look);
    })();
    """

    static func install(in config: WKWebViewConfiguration) {
        guard on else { return }
        config.userContentController.add(Reporter(), name: "startprobe")
        config.userContentController.addUserScript(
            WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }

    private final class Reporter: NSObject, WKScriptMessageHandler {
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if DebugStartProbe.page.isEmpty, let body = message.body as? String, let data = body.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { DebugStartProbe.page = json }
            DebugStartProbe.mark("frame")
        }
    }
}

/// The probe's line for StartUITests, which reads it through accessibility: a speck in the corner, not for the eye
struct DebugStartLabel: View {
    @State private var line = ""

    var body: some View {
        Text(line.isEmpty ? " " : line)
            .font(.system(size: 1))
            .frame(width: 2, height: 2)
            .opacity(0.02)
            .allowsHitTesting(false)
            .accessibilityIdentifier("start-probe")
            .accessibilityLabel(line)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .onReceive(NotificationCenter.default.publisher(for: .startProbe)) { _ in line = DebugStartProbe.line }
    }
}

extension Notification.Name {
    static let startProbe = Notification.Name("DebugStartProbe.said")
}
#endif
