import CoreLocation
import UIKit
import WebKit

/// Where the device is, for the page's Maps view (Nightdrive #6022, protocol.md › The app, bridge 9): one position for each
/// press of its button, never followed. Only the saved computer's page, in its main frame, may ask, as for dictation. The
/// page keeps it to itself: nothing here or there sends it to the computer or the Hub, and it isn't logged.
@MainActor
final class HereBridge: NSObject, WKScriptMessageHandler {
    let machine: URL

    init(machine: URL) {
        self.machine = machine
        super.init()
    }

    func install(in config: WKWebViewConfiguration) {
        config.userContentController.add(self, name: HereScript.handlerName)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.belongs(to: machine),
              let body = message.body as? [String: Any], let op = body["op"] as? String else { return }
        switch op {
        case "ask":
            guard let id = body["id"] as? Int, let web = message.webView else { return }
            Task { [weak web] in
                let said = await answer()
                guard let web else { return }
                send(said, id: id, to: web)
            }
        case "settings":
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        default: break
        }
    }

    /// The page says it in words: denied (iOS's Settings help), off (Location Services of the whole device), failed
    private func answer() async -> [String: Any] {
        // Only while the user is looking: with Always, a page in the background could ask too
        guard UIApplication.shared.applicationState != .background else { return ["error": "failed"] }
        do {
            let here = try await LocationCenter.shared.here()
            guard here.horizontalAccuracy >= 0 else { return ["error": "failed"] }
            return ["lat": here.coordinate.latitude, "lon": here.coordinate.longitude,
                    "accuracy": here.horizontalAccuracy, "precise": LocationCenter.shared.precise]
        } catch LocationCenter.Refused.denied {
            return ["error": "denied"]
        } catch LocationCenter.Refused.off {
            return ["error": "off"]
        } catch {
            return ["error": "failed"]
        }
    }

    private func send(_ said: [String: Any], id: Int, to web: WKWebView) {
        // The page that asked, and not one the view has gone to since
        guard Machine.isSameOrigin(web.url, as: machine) else { return }
        var payload = said
        payload["id"] = id
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.nightdrive?._here?.(\(json))", completionHandler: nil)
    }
}
