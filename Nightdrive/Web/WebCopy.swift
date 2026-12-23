import CryptoKit
import Foundation

/// The app's copy of one computer's Companion page (Nightdrive #4071), so the app opens with the computer off too:
///
/// ```
/// ROOT/current/<name>           the page's files, as the manifest names them (index.html, fonts/inter …)
/// ROOT/current/.manifest.json   the manifest they match (WebManifest)
/// ROOT/next, ROOT/old           while a sync puts the new copy together, and the one it replaces, for a moment
/// ```
///
/// `sync` asks the computer for its manifest and fetches only the files whose hash changed, from their own addresses,
/// each checked against its hash; the new copy replaces the old whole, or not at all. A file that changed between the
/// manifest and its fetch fails the check: the copy stays as it was and the next sync tries again.
/// ROOT is Application Support/Web/<host>-<port> in the app, a temporary folder in the tests. Foundation only.
actor WebCopy {
    enum Failure: Error, Equatable {
        case status(Int)            // the computer answered, not with the manifest (404: a Nightdrive before #4071)
        case notManifest            // an answer that isn't a manifest
        case mismatch(String)       // a file that isn't what the manifest says (changed meanwhile)
        case tooLarge(String)       // a file (or the manifest) over its size or maxFile: refused, not read on (#5622)
    }

    static let manifestName = ".manifest.json"
    /// The most a page file (or the manifest) may be: the page's biggest, a font, is some hundreds of KB. A computer's
    /// answer without end, or a manifest listing a huge file, would otherwise be read until memory runs out (#5622)
    static let maxFile = 16 << 20
    /// A request's timeout for a page file: the longest wait for its next bytes
    static let fileTimeout: TimeInterval = 30

    let root: URL
    let machine: URL
    private let session: URLSession
    private(set) var manifest: WebManifest?
    private var running: Task<Bool, Error>?

    init(root: URL, machine: URL, session: URLSession = WebCopy.makeSession()) {
        self.root = root
        self.machine = machine
        self.session = session
        manifest = Self.load(root.appendingPathComponent("current", isDirectory: true))
    }

    /// Ephemeral, no cache or cookies: every answer from the computer, and a whole sync ends within its resource
    /// timeout, not URLSession.shared's seven days of a body that trickles in (#5622). `protocols` are asked first: a
    /// session of its own doesn't know those registered for URLSession.shared (the app's DemoProtocol, #5770)
    static func makeSession(protocols: [URLProtocol.Type] = []) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = fileTimeout
        config.timeoutIntervalForResource = 120
        config.protocolClasses = protocols + (config.protocolClasses ?? [])
        return URLSession(configuration: config)
    }

    static func appDefault(machine: URL, protocols: [URLProtocol.Type] = []) -> WebCopy {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let key = "\(machine.host ?? "computer")-\(machine.port ?? 443)"
        return WebCopy(root: support.appendingPathComponent("Web/\(key)", isDirectory: true), machine: machine,
                       session: makeSession(protocols: protocols))
    }

    nonisolated var current: URL { root.appendingPathComponent("current", isDirectory: true) }

    var hasCopy: Bool { manifest != nil }

    /// A file of the copy, with its Content-Type: nil when the manifest doesn't list it or it is gone
    func file(_ name: String) -> (data: Data, type: String)? {
        guard let entry = manifest?.files[name], WebManifest.isSafe(name),
              let data = try? Data(contentsOf: Self.join(current, name)) else { return nil }
        return (data, entry.type)
    }

    /// Brings the copy up to the computer's page: true when it changed. Throws when the computer didn't answer, or
    /// not with its manifest; a sync already running is waited for rather than run twice.
    @discardableResult
    func sync(timeout: TimeInterval) async throws -> Bool {
        if let running { return try await running.value }
        let task = Task { try await self.run(timeout: timeout) }
        running = task
        defer { running = nil }
        return try await task.value
    }

    private func run(timeout: TimeInterval) async throws -> Bool {
        let (status, data) = try await fetch("api/app/manifest", timeout: timeout, limit: Self.maxFile)
        guard status != 0 else { throw Failure.notManifest }
        guard status == 200 else { throw Failure.status(status) }
        guard let new = try? JSONDecoder().decode(WebManifest.self, from: data), new.isValid else {
            throw Failure.notManifest
        }
        if new == manifest && intact(new) { return false }

        let fm = FileManager.default
        let next = root.appendingPathComponent("next", isDirectory: true)
        try? fm.removeItem(at: next)
        try fm.createDirectory(at: next, withIntermediateDirectories: true)
        for (name, entry) in new.files {
            let dest = Self.join(next, name)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Unchanged: the copy's own file, when it still is what its hash says
            if manifest?.files[name]?.sha256 == entry.sha256, let kept = try? Data(contentsOf: Self.join(current, name)),
               Self.hash(kept) == entry.sha256 {
                try kept.write(to: dest)
                continue
            }
            guard entry.size <= Self.maxFile else { throw Failure.tooLarge(name) }
            let (code, body) = try await fetch(name, timeout: Self.fileTimeout, limit: entry.size)
            guard code == 200 else { throw Failure.status(code) }
            guard Self.hash(body) == entry.sha256 else { throw Failure.mismatch(name) }
            try body.write(to: dest)
        }
        try JSONEncoder().encode(new).write(to: next.appendingPathComponent(Self.manifestName))

        let old = root.appendingPathComponent("old", isDirectory: true)
        try? fm.removeItem(at: old)
        if fm.fileExists(atPath: current.path) { try fm.moveItem(at: current, to: old) }
        try fm.moveItem(at: next, to: current)
        try? fm.removeItem(at: old)
        manifest = new
        return true
    }

    /// (status, body) of name, its body never more than `limit`: a Content-Length over it is refused unread, a body
    /// past it stops being read. Status 0: not an HTTP answer
    private func fetch(_ name: String, timeout: TimeInterval, limit: Int) async throws -> (Int, Data) {
        let (bytes, response) = try await session.bytes(for: request(name, timeout: timeout))
        defer { bytes.task.cancel() }       // a body left unread isn't waited for
        guard let http = response as? HTTPURLResponse else { return (0, Data()) }
        guard http.statusCode == 200 else { return (http.statusCode, Data()) }
        if let length = http.value(forHTTPHeaderField: "Content-Length"),
           !length.utf8.allSatisfy({ (0x30...0x39).contains($0) }) || Int(length).map({ $0 > limit }) ?? true {
            throw Failure.tooLarge(name)
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw Failure.tooLarge(name) }
            data.append(byte)
        }
        return (200, data)
    }

    /// Every file of the manifest is in the copy (a file lost some other way is fetched again)
    private func intact(_ m: WebManifest) -> Bool {
        m.files.keys.allSatisfy { FileManager.default.fileExists(atPath: Self.join(current, $0).path) }
    }

    private func request(_ name: String, timeout: TimeInterval) -> URLRequest {
        let url = URL(string: name, relativeTo: machine)!.absoluteURL
        return URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
    }

    private static func load(_ dir: URL) -> WebManifest? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(manifestName)),
              let m = try? JSONDecoder().decode(WebManifest.self, from: data), m.isValid else { return nil }
        return m
    }

    static func join(_ dir: URL, _ name: String) -> URL {
        name.split(separator: "/").reduce(dir) { $0.appendingPathComponent(String($1)) }
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
