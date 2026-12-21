import Foundation

/// A redirect is followed only to where the request was going: the same scheme, host and port (#5623, the audit's I5).
/// URLSession follows a redirect anywhere by itself, and takes the request's headers (X-Companion, the page's own) and a
/// 307/308's body with it: a computer, or anything between it and the app, could send the page's notes or a recording
/// on to another host. Refused, the redirect's own answer (its 3xx) is the request's answer.
/// ProxyLoad (the page's `/api/…`), DesktopAPI and RecorderSender (the app's own requests to the computer) use it.
final class SameOriginRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = SameOriginRedirects()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(Self.follows(from: task.originalRequest?.url, to: request.url) ? request : nil)
    }

    /// Whether a redirect from `from` to `to` stays on the same origin. Only http(s): the copy's nightdrive:// is no
    /// place for a request to the computer to go.
    static func follows(from: URL?, to: URL?) -> Bool {
        guard let from, let to, let scheme = from.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = from.host?.lowercased(), !host.isEmpty else { return false }
        return to.scheme?.lowercased() == scheme && to.host?.lowercased() == host
            && port(to.port, scheme) == port(from.port, scheme)
    }

    private static func port(_ port: Int?, _ scheme: String) -> Int {
        port ?? (scheme == "http" ? 80 : 443)
    }
}
