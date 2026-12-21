import UIKit
import WebKit

/// Where the web view may go, and what the app shows when the computer can't be reached. The computer's own pages stay
/// in the app (from its copy, nightdrive://, or from the computer); any other link opens in Safari. A load that fails,
/// or a page the computer refuses (403: not its own Tailscale user), is handed to `failed` with words for the user; a
/// load that works clears it.
@MainActor
final class WebNavigation: NSObject, WKNavigationDelegate {
    let machine: URL
    /// The page's address: the app's copy (Machine.appURL), or the computer's own for a Nightdrive before #4071
    let start: URL
    var failed: (String?) -> Void
    /// Each load that finished: the page's scripts have run (a tapped notification's event waits for it)
    var finished: () -> Void = {}

    init(machine: URL, start: URL, failed: @escaping (String?) -> Void) {
        self.machine = machine
        self.start = start
        self.failed = failed
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        #if DEBUG
        DebugStartProbe.mark("policy")
        #endif
        let mainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        let tapped = navigationAction.navigationType == .linkActivated
        switch NavigationPolicy.decide(navigationAction.request.url, mainFrame: mainFrame, tapped: tapped, machine: machine) {
        case .allow:
            decisionHandler(.allow)
        case .openOutside(let url):
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
        case .cancel:
            decisionHandler(.cancel)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse,
           http.statusCode >= 400 {
            failed(Self.refusal(http.statusCode))
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        failed(nil)
        finished()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        report(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        report(error)
    }

    /// iOS ends a web view's content process now and then (memory, a long time in the background): load it again
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.load(URLRequest(url: start))
    }

    private func report(_ error: Error) {
        let e = error as NSError
        // A load replaced by another (a reload, the page's own navigation) isn't a failure
        if e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled { return }
        // The response policy above cancelled it and has already said why
        if e.domain == "WebKitErrorDomain" && e.code == 102 { return }
        failed(Self.words(for: e))
    }

    static func words(for e: NSError) -> String {
        guard e.domain == NSURLErrorDomain else { return e.localizedDescription }
        switch e.code {
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return "The address isn't known here. Is Tailscale on, on this device?"
        case NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost:
            return "The computer doesn't answer. Is it awake, with Tailscale on and Companion turned on (Settings › Companion)?"
        case NSURLErrorNotConnectedToInternet:
            return "This device is offline."
        case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateHasBadDate, NSURLErrorSecureConnectionFailed:
            return "The computer's certificate isn't valid for this address. Use the whole name Settings › Companion shows."
        default:
            return e.localizedDescription
        }
    }

    static func refusal(_ status: Int) -> String {
        switch status {
        case 401, 403: "The computer let nobody in: Companion opens only for its own Tailscale user, from their own devices."
        case 502, 503: "Companion isn't running on the computer. Turn it on in Settings › Companion."
        default: "The computer answered \(status)."
        }
    }
}
