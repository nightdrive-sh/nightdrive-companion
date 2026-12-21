import Foundation

/// Where the web view may go (WebNavigation asks): the computer's own pages stay in the app, from its copy
/// (nightdrive://) or from the computer; a frame inside the page loads as it likes; any other link the user taps leaves
/// the app for Safari (or Mail, Phone), and anything else is refused. Apart from WebKit, so it is tested.
///
/// Only a tapped link leaves (#5623, the audit's L7): a script's `location = …` or window.open, in the page or in
/// something it shows, would otherwise open Safari, Mail or Phone on its own. The page opens other sites only with
/// links the user taps (`<a target=_blank>`: markdown.js, inbox buttons, Today's Join, Reader, Ask's cards); its own
/// script navigations (boot.js's retry, reload.js) stay on the computer.
enum NavigationPolicy: Equatable {
    case allow
    case openOutside(URL)
    case cancel

    /// Schemes another app opens: a link in a session's text, an address, a number
    static let outside = ["http", "https", "mailto", "tel"]

    /// tapped: WebKit's navigationType is .linkActivated
    static func decide(_ url: URL?, mainFrame: Bool, tapped: Bool, machine: URL) -> NavigationPolicy {
        if !mainFrame || Machine.isSameOrigin(url, as: machine) || url?.scheme?.lowercased() == "about" {
            return .allow
        }
        return outsideLink(url, tapped: tapped).map(NavigationPolicy.openOutside) ?? .cancel
    }

    /// The address another app opens, for a link the user tapped (a new window's too: MicrophonePermission)
    static func outsideLink(_ url: URL?, tapped: Bool) -> URL? {
        guard tapped, let url, outside.contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }
}
