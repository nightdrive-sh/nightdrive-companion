import UIKit
import WebKit

/// The reason the shell exists (Dashboard #3173): Companion as a home-screen web app forgets its microphone permission,
/// and iOS asks again and again. In the app, iOS asks once for the app (NSMicrophoneUsageDescription), and this
/// delegate answers the page's own request itself, so the page never asks: the microphone, and only the microphone, for
/// the saved computer's page. Anything else (a camera, another site in a link) is refused.
@MainActor
final class MicrophonePermission: NSObject, WKUIDelegate {
    let machine: URL

    init(machine: URL) {
        self.machine = machine
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
    ) {
        decisionHandler(type == .microphone && origin.belongs(to: machine) ? .grant : .deny)
    }

    /// A link the page opens in a new window (target=_blank: links in a session's text, web/markdown.js) goes to Safari,
    /// not into a second web view the app has no way back from
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            UIApplication.shared.open(url)
        }
        return nil
    }
}

extension WKSecurityOrigin {
    /// Whether this is the saved computer's page, from the computer or from the app's copy of it: the microphone and the
    /// speech bridge are only for it
    func belongs(to machine: URL) -> Bool {
        // The page from the app's copy (nightdrive://<computer>/, AppScheme) is the computer's page too
        if `protocol`.lowercased() == AppScheme.scheme {
            return host.lowercased() == Machine.appURL(machine).host
        }
        // WKSecurityOrigin says port 0 for the scheme's default
        let ownPort = port == 0 ? 443 : port
        return `protocol`.lowercased() == machine.scheme?.lowercased()
            && host.lowercased() == machine.host?.lowercased()
            && ownPort == (machine.port ?? 443)
    }
}
