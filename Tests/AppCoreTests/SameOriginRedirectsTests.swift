import Foundation
import XCTest

@testable import AppCore

/// A request to the computer follows a redirect only on the computer (#5623): through a real URLSession, against a
/// stub that redirects, so it is URLSession's own following that is checked, not only the rule
final class SameOriginRedirectsTests: XCTestCase {
    /// Answers each request from `routes` by its whole address, and notes what was asked
    final class Stub: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var asked: [String] = []
        static let routes: [String: (Int, [String: String])] = [
            "https://laptop.tailnet.ts.net:8443/api/away": (307, ["Location": "https://elsewhere.example/steal"]),
            "https://laptop.tailnet.ts.net:8443/api/port": (302, ["Location": "https://laptop.tailnet.ts.net:9999/x"]),
            "https://laptop.tailnet.ts.net:8443/api/http": (302, ["Location": "http://laptop.tailnet.ts.net:8443/x"]),
            "https://laptop.tailnet.ts.net:8443/api/old": (308, ["Location": "/api/new"]),
            "https://laptop.tailnet.ts.net:8443/api/new": (200, [:]),
        ]

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let url = request.url!
            Self.asked.append(url.absoluteString)
            let (status, headers) = Self.routes[url.absoluteString] ?? (200, [:])
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            if status / 100 == 3, let location = headers["Location"],
               let next = URL(string: location, relativeTo: url)?.absoluteURL {
                var redirect = request
                redirect.url = next
                // Followed, URLSession stops this load and starts the next; refused, the 3xx below is the answer
                client?.urlProtocol(self, wasRedirectedTo: redirect, redirectResponse: response)
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("ok".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    var session: URLSession!

    override func setUp() {
        Stub.asked = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        config.timeoutIntervalForRequest = 5     // a load nobody answers fails the test, not the run
        session = URLSession(configuration: config)
    }

    func post(_ path: String) async throws -> Int {
        var req = URLRequest(url: URL(string: "https://laptop.tailnet.ts.net:8443\(path)")!)
        req.httpMethod = "POST"
        req.setValue("1", forHTTPHeaderField: "X-Companion")
        req.httpBody = Data("the page's notes".utf8)
        let (_, response) = try await session.data(for: req, delegate: SameOriginRedirects.shared)
        return (response as! HTTPURLResponse).statusCode
    }

    func testARedirectOffTheComputerIsRefused() async throws {
        let status = try await post("/api/away")
        XCTAssertEqual(status, 307, "the redirect's own answer, not the other host's")
        XCTAssertFalse(Stub.asked.contains { $0.contains("elsewhere.example") }, "\(Stub.asked)")
    }

    func testAnotherPortOrSchemeIsAnotherPlace() async throws {
        let port = try await post("/api/port")
        let http = try await post("/api/http")
        XCTAssertEqual(port, 302)
        XCTAssertEqual(http, 302)
        XCTAssertEqual(Stub.asked.count, 2, "\(Stub.asked)")
    }

    func testARedirectOnTheComputerIsFollowed() async throws {
        let status = try await post("/api/old")
        XCTAssertEqual(status, 200)
        XCTAssertEqual(Stub.asked.last, "https://laptop.tailnet.ts.net:8443/api/new")
    }

    func testTheRule() {
        let from = URL(string: "https://Laptop.tailnet.ts.net:8443/api/x")
        XCTAssertTrue(SameOriginRedirects.follows(from: from, to: URL(string: "https://laptop.tailnet.ts.net:8443/y")))
        XCTAssertTrue(SameOriginRedirects.follows(from: URL(string: "https://a.example/"), to: URL(string: "https://a.example:443/")))
        XCTAssertFalse(SameOriginRedirects.follows(from: from, to: URL(string: "nightdrive://laptop.tailnet.ts.net-8443/")))
        XCTAssertFalse(SameOriginRedirects.follows(from: from, to: URL(string: "https://laptop.tailnet.ts.net.evil.example:8443/")))
        XCTAssertFalse(SameOriginRedirects.follows(from: from, to: nil))
        XCTAssertFalse(SameOriginRedirects.follows(from: URL(string: "nightdrive://x-1/"), to: URL(string: "nightdrive://x-1/y")))
    }
}
