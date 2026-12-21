import Foundation
import WebKit

/// One of the page's requests on its way to the computer and back (AppScheme, Nightdrive #4071): the computer's answer
/// goes to the page as it comes, piece by piece, so the event stream streams and a video gets its ranges. Its headers
/// are the copy's own (the Content-Security-Policy …) and the few of the computer's the page needs (WebAPI). A request
/// that can't reach the computer tells the link it is off and gets 503, as one made while it is off does.
/// Runs on the main queue (AppScheme's session), as the page's task wants.
@MainActor
final class ProxyLoad: NSObject, URLSessionDataDelegate {
    private let task: any WKURLSchemeTask
    private let link: ComputerLink
    private let headers: [String: String]
    private let done: () -> Void
    private var load: URLSessionDataTask?
    private var answered = false        // the page has the response's head
    private var over = false            // stopped by the page, or finished

    init(task: any WKURLSchemeTask, link: ComputerLink, headers: [String: String], done: @escaping () -> Void) {
        self.task = task
        self.link = link
        self.headers = headers
        self.done = done
    }

    func start(_ request: URLRequest, in session: URLSession) {
        let load = session.dataTask(with: request)
        load.delegate = self
        self.load = load
        load.resume()
    }

    /// The page stopped it (it left, or closed its stream)
    func cancel() {
        over = true
        load?.cancel()
    }

    /// Only on the computer: a redirect elsewhere would take the page's headers and a POST's body with it (#5623). The
    /// page gets the 3xx itself then.
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                                newRequest request: URLRequest,
                                completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        SameOriginRedirects.shared.urlSession(session, task: task, willPerformHTTPRedirection: response,
                                              newRequest: request, completionHandler: completionHandler)
    }

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                                completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        MainActor.assumeIsolated {
            guard !over, let http = response as? HTTPURLResponse, let url = task.request.url else {
                return completionHandler(.cancel)
            }
            link.heard()
            var fields = headers
            for name in WebAPI.responseHeaders {
                if let value = http.value(forHTTPHeaderField: name) { fields[name] = value }
            }
            guard let head = HTTPURLResponse(url: url, statusCode: http.statusCode, httpVersion: "HTTP/1.1",
                                             headerFields: fields) else { return completionHandler(.cancel) }
            answered = true
            task.didReceive(head)
            completionHandler(.allow)
        }
    }

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        MainActor.assumeIsolated {
            guard !over else { return }
            link.heard()
            task.didReceive(data)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task _: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated { finish(error) }
    }

    private func finish(_ error: Error?) {
        defer { done() }
        guard !over else { return }
        over = true
        guard let error else { return task.didFinish() }
        if (error as NSError).code == NSURLErrorCancelled { return }
        if answered {
            // Cut off midway (the event stream when the computer went): the page notices and asks again
            task.didFailWithError(error)
            return
        }
        link.lost(error)
        guard let url = task.request.url else { return }
        let body = (try? JSONSerialization.data(withJSONObject: ["error": "\(link.name) isn't on"])) ?? Data()
        var fields = headers
        fields["Content-Type"] = "application/json"
        fields["Content-Length"] = String(body.count)
        if let head = HTTPURLResponse(url: url, statusCode: 503, httpVersion: "HTTP/1.1", headerFields: fields) {
            task.didReceive(head)
            task.didReceive(body)
        }
        task.didFinish()
    }
}
