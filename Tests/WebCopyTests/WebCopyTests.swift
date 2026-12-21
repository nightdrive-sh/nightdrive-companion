import CryptoKit
import Foundation
import XCTest

@testable import WebCopy

/// A computer made of a dictionary: path → (status, body). Counts what was asked for.
final class StubComputer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var files: [String: (Int, Data)] = [:]
    nonisolated(unsafe) static var asked: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        Self.asked.append(path)
        let (status, body) = Self.files[path] ?? (404, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class WebCopyTests: XCTestCase {
    var root: URL!
    var copy: WebCopy!
    let machine = URL(string: "https://laptop.tailnet.ts.net:8443/")!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubComputer.self]
        copy = WebCopy(root: root, machine: machine, session: URLSession(configuration: config))
        StubComputer.files = [:]
        StubComputer.asked = []
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    func hash(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }

    /// The computer serves FILES, and a manifest of them (with `lie`, one hash that doesn't match its file)
    func serve(_ files: [String: String], version: String, lie: String? = nil) throws {
        var entries: [String: Any] = [:]
        for (name, body) in files {
            StubComputer.files["/" + name] = (200, Data(body.utf8))
            entries[name] = ["sha256": name == lie ? hash("other") : hash(body), "size": body.utf8.count, "type": "text/plain"]
        }
        let manifest: [String: Any] = ["version": version, "index": "index.html", "files": entries,
                                       "headers": ["Content-Security-Policy": "default-src 'self'"]]
        StubComputer.files["/api/app/manifest"] = (200, try JSONSerialization.data(withJSONObject: manifest))
    }

    func testFirstSyncThenOnlyWhatChanged() async throws {
        try serve(["index.html": "<p>", "app.js": "v1", "fonts/inter": "font"], version: "1")
        let first = try await copy.sync(timeout: 5)
        XCTAssertTrue(first)
        let app = await copy.file("app.js")
        XCTAssertEqual(app?.data, Data("v1".utf8))
        let font = await copy.file("fonts/inter")
        XCTAssertEqual(font?.data, Data("font".utf8))

        StubComputer.asked = []
        let again = try await copy.sync(timeout: 5)
        XCTAssertFalse(again)
        XCTAssertEqual(StubComputer.asked, ["/api/app/manifest"])

        try serve(["index.html": "<p>", "app.js": "v2", "fonts/inter": "font"], version: "2")
        StubComputer.asked = []
        let changed = try await copy.sync(timeout: 5)
        XCTAssertTrue(changed)
        XCTAssertEqual(StubComputer.asked.sorted(), ["/api/app/manifest", "/app.js"])
        let newApp = await copy.file("app.js")
        XCTAssertEqual(newApp?.data, Data("v2".utf8))
        let version = await copy.manifest?.version
        XCTAssertEqual(version, "2")
    }

    func testAFileNotAsItsHashKeepsTheOldCopyWhole() async throws {
        try serve(["index.html": "<p>", "app.js": "v1"], version: "1")
        try await copy.sync(timeout: 5)
        try serve(["index.html": "<p>new", "app.js": "v2"], version: "2", lie: "app.js")
        do {
            try await copy.sync(timeout: 5)
            XCTFail("a file that isn't its hash")
        } catch WebCopy.Failure.mismatch(let name) {
            XCTAssertEqual(name, "app.js")
        }
        let index = await copy.file("index.html")
        XCTAssertEqual(index?.data, Data("<p>".utf8))
        let version = await copy.manifest?.version
        XCTAssertEqual(version, "1")
    }

    func testAnOlderNightdriveHasNoManifest() async {
        do {
            try await copy.sync(timeout: 5)
            XCTFail("no manifest")
        } catch {
            XCTAssertEqual(error as? WebCopy.Failure, .status(404))
        }
        let has = await copy.hasCopy
        XCTAssertFalse(has)
    }

    func testTheCopyOutlivesTheApp() async throws {
        try serve(["index.html": "<p>"], version: "1")
        try await copy.sync(timeout: 5)
        let reopened = WebCopy(root: root, machine: machine)
        let version = await reopened.manifest?.version
        XCTAssertEqual(version, "1")
    }

    func testAManifestNamingAFileOutsideIsRefused() async throws {
        let manifest: [String: Any] = ["version": "1", "index": "index.html", "headers": [:],
                                       "files": ["index.html": ["sha256": hash("x"), "size": 1, "type": "text/html"],
                                                 "../evil": ["sha256": hash("x"), "size": 1, "type": "text/plain"]]]
        StubComputer.files["/api/app/manifest"] = (200, try JSONSerialization.data(withJSONObject: manifest))
        do {
            try await copy.sync(timeout: 5)
            XCTFail("an unsafe name")
        } catch {
            XCTAssertEqual(error as? WebCopy.Failure, .notManifest)
        }
    }
}

final class WebAPITests: XCTestCase {
    func testOnlyCompanionsOwnRequests() {
        XCTAssertTrue(WebAPI.allows(method: "GET", path: "/api/state"))
        XCTAssertTrue(WebAPI.allows(method: "GET", path: "/api/events"))
        XCTAssertTrue(WebAPI.allows(method: "POST", path: "/api/sessions/abc%20d/send"))
        XCTAssertTrue(WebAPI.allows(method: "GET", path: "/api/inbox/1/files/a%20b.png"))
        XCTAssertFalse(WebAPI.allows(method: "GET", path: "/index.html"))
        XCTAssertFalse(WebAPI.allows(method: "GET", path: "/api"))
        XCTAssertFalse(WebAPI.allows(method: "GET", path: "/api/"))
        XCTAssertFalse(WebAPI.allows(method: "DELETE", path: "/api/state"))
        XCTAssertFalse(WebAPI.allows(method: "PUT", path: "/api/state"))
        XCTAssertFalse(WebAPI.allows(method: "GET", path: "/api/../etc"))
        XCTAssertFalse(WebAPI.allows(method: "GET", path: "/api/%2e%2e/etc"))
        XCTAssertFalse(WebAPI.allows(method: "GET", path: "/api/a%2Fb"))
        XCTAssertFalse(WebAPI.allows(method: "GET", path: "/api//x"))
    }

    func testManifestNames() {
        XCTAssertTrue(WebManifest.isSafe("app.js"))
        XCTAssertTrue(WebManifest.isSafe("fonts/inter"))
        for bad in ["", "/app.js", "../x", "a/../b", ".manifest.json", "a//b", "a\\b", "fonts/",
                    "https:other.example/x", "file:x", "a?b", "a#b"] {
            XCTAssertFalse(WebManifest.isSafe(bad), bad)
        }
    }
}
