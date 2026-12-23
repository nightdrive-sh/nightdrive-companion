import Foundation
import Network

/// Podcasts' requests from this device (Nightdrive #5741): feeds, Apple's directory, pictures, and where an episode's
/// sound really is. Every address is one a feed's maker wrote, so only the public web is asked (PodcastAddress), at each
/// redirect too, by https, and never more than a size and a time. Nothing of the user goes along: no cookies, no
/// account, the app's plain User-Agent.
enum PodcastNet {
    struct Problem: LocalizedError {
        let message: String
        /// Nothing answered: this device's network, perhaps, rather than the podcast's host
        var offline = false
        var errorDescription: String? { message }
    }

    static let feedMax = 32 << 20, pictureMax = 12 << 20       // bytes
    private static let timeout: TimeInterval = 45

    /// Refuses a redirect to where the first address couldn't have gone, and takes one to http by https (iOS would
    /// refuse it: many a podcast's chain of counters has one)
    ///
    /// And stops an answer longer than `limit` as it comes: a feed's maker could have one without an end
    private final class Rules: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let local: Bool, limit: Int64
        private let lock = NSLock()
        private var watch: NSKeyValueObservation?
        private var over = false
        var tooBig: Bool { lock.withLock { over } }

        init(local: Bool, limit: Int = .max) {
            self.local = local
            self.limit = Int64(limit)
        }

        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            let watch = task.observe(\.countOfBytesReceived) { [weak self] task, _ in
                guard let self, task.countOfBytesReceived > self.limit else { return }
                self.lock.withLock { self.over = true }
                task.cancel()
            }
            lock.withLock { self.watch = watch }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler done: @escaping (URLRequest?) -> Void) {
            guard let to = request.url, let url = PodcastAddress.ask(to.absoluteString, local: local) else { return done(nil) }
            var r = request
            r.url = url
            done(r)
        }
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = timeout
        return URLSession(configuration: c)
    }()

    private static func url(_ address: String, local: Bool) throws -> URL {
        guard let url = PodcastAddress.ask(address, local: local) else { throw Problem(message: "That address can't be asked.") }
        return url
    }

    static func problem(_ error: any Error) -> Problem {
        if let p = error as? Problem { return p }
        guard let e = error as? URLError else { return Problem(message: error.localizedDescription) }
        switch e.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
            return Problem(message: "No network", offline: true)
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return Problem(message: "\(e.failingURL?.host ?? "It") didn't answer", offline: true)
        case .appTransportSecurityRequiresSecureConnection, .secureConnectionFailed, .serverCertificateUntrusted,
             .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot:
            return Problem(message: "\(e.failingURL?.host ?? "It") has no secure connection")
        default: return Problem(message: e.localizedDescription)
        }
    }

    private static func check(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw Problem(message: "It didn't answer") }
        guard (200...299).contains(http.statusCode) else {
            // A redirect left as an answer is one Rules refused
            throw Problem(message: (300...399).contains(http.statusCode) ? "It leads to an address that can't be asked."
                          : "\(http.url?.host ?? "It") answered \(http.statusCode)")
        }
        return http
    }

    /// The answer whole, at most `limit` bytes. Through a file: what comes is not held in memory before it is measured
    static func data(_ address: String, limit: Int, local: Bool = false) async throws -> Data {
        let rules = Rules(local: local, limit: limit)
        do {
            let (file, response) = try await session.download(for: URLRequest(url: url(address, local: local)), delegate: rules)
            defer { try? FileManager.default.removeItem(at: file) }
            _ = try check(response)
            let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
            guard size <= limit else { throw Problem(message: "It is too big") }
            return try Data(contentsOf: file)
        } catch {
            throw rules.tooBig ? Problem(message: "It is too big") : problem(error)
        }
    }

    /// Where an episode's sound is, its redirects followed under the rules above: what the player and a download then ask
    /// for. Refused when a page comes in the sound's place (a hotel's login, a lost file)
    static func sound(_ address: String, local: Bool) async throws -> URL {
        do {
            var request = URLRequest(url: try url(address, local: local))
            request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
            let (bytes, response) = try await session.bytes(for: request, delegate: Rules(local: local))
            bytes.task.cancel()         // its answer's head was all that was asked: a server without ranges sends it whole
            let http = try check(response)
            guard !isPage(http.mimeType) else { throw Problem(message: "The server gave a web page, not the episode") }
            guard let at = http.url else { throw Problem(message: "It didn't answer") }
            return at
        } catch {
            throw problem(error)
        }
    }

    static func isPage(_ type: String?) -> Bool { ["text/html", "application/xhtml+xml"].contains(type?.lowercased() ?? "") }

    // MARK: The network

    enum Reach { case none, costly, free }

    /// The device's network as it is now: Up Next's episodes come by themselves only over one that costs nothing
    @MainActor private(set) static var reach: Reach = .free
    @MainActor static var changed: () -> Void = {}
    private static let monitor = NWPathMonitor()

    @MainActor static func watch() {
        monitor.pathUpdateHandler = { path in
            let now: Reach = path.status != .satisfied ? .none : path.isExpensive || path.isConstrained ? .costly : .free
            Task { @MainActor in
                guard now != reach else { return }
                reach = now
                changed()
            }
        }
        monitor.start(queue: DispatchQueue(label: "podcasts.path"))
    }
}
