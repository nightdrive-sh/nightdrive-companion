import Foundation

/// Where the web view may go (WebNavigation asks): the computer's own pages stay in the app, from its copy
/// (nightdrive://) or from the computer; a frame inside the page loads as it likes; any other link the page follows
/// leaves the app for Safari (or Mail, Phone), and anything else is refused. Apart from WebKit, so it is tested.
enum NavigationPolicy: Equatable {
    case allow
    case openOutside(URL)
    case cancel

    /// Schemes another app opens: a link in a session's text, an address, a number
    static let outside = ["http", "https", "mailto", "tel"]

    static func decide(_ url: URL?, mainFrame: Bool, machine: URL) -> NavigationPolicy {
        if !mainFrame || Machine.isSameOrigin(url, as: machine) || url?.scheme?.lowercased() == "about" {
            return .allow
        }
        if let url, outside.contains(url.scheme?.lowercased() ?? "") { return .openOutside(url) }
        return .cancel
    }
}
