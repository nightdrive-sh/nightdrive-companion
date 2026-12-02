import Foundation
import XCTest

@testable import HubSync

/// The Hub's shared cases (its tests/cases/*.json: the protocol's contract), run through the app's own client: its
/// URLs, encoding and answers as the Python server's own test runs them (tests/cases_test.py), and its name rules.
final class CasesTests: XCTestCase {
    func testProtocolScenarios() async throws {
        let doc = try JSONSerialization.jsonObject(with: TestHub.cases("protocol.json")) as! [String: Any]
        let scenarios = doc["scenarios"] as! [[String: Any]]
        XCTAssertGreaterThan(scenarios.count, 5)
        for sc in scenarios {
            let name = sc["name"] as! String
            let hub = try TestHub()
            let client = hub.client
            let server = try await client.info().server
            for (i, st) in (sc["steps"] as! [[String: Any]]).enumerated() {
                let req = st["request"] as! [String: Any]
                let method = req["method"] as! String, target = req["url"] as! String
                let (status, http, body) = try await client.request(
                    method, target, body: (req["body"] as? String).map { Data($0.utf8) },
                    headers: req["headers"] as? [String: String] ?? [:])
                let problems = Self.check(st["expect"] as! [String: Any], status, http, body)
                XCTAssert(problems.isEmpty, "\(name), step \(i + 1) \(method) \(target): \(problems.joined(separator: "; "))")
                XCTAssertEqual(http.value(forHTTPHeaderField: "Hub-Server"), server, "\(name), step \(i + 1)")
            }
        }
    }

    func testNames() throws {
        let doc = try JSONSerialization.jsonObject(with: TestHub.cases("names.json")) as! [String: Any]
        let collections = doc["collections"] as! [String: [String]]
        let paths = doc["paths"] as! [String: [String]]
        for n in collections["valid"]! { XCTAssertTrue(HubNames.isCollection(n), "collection \(n.debugDescription)") }
        for n in collections["invalid"]! { XCTAssertFalse(HubNames.isCollection(n), "collection \(n.debugDescription)") }
        for p in paths["valid"]! { XCTAssertTrue(HubNames.isPath(p), "path \(p.debugDescription)") }
        for p in paths["invalid"]! { XCTAssertFalse(HubNames.isPath(p), "path \(p.debugDescription)") }
    }

    // MARK: The cases' matching (tests/cases_test.py's check and subset)

    static func check(_ expect: [String: Any], _ status: Int, _ http: HTTPURLResponse, _ body: Data) -> [String] {
        var out: [String] = []
        let want = expect["status"] as! Int
        if status != want { out.append("status: want \(want), got \(status)") }
        for (name, value) in expect["headers"] as? [String: Any] ?? [:] {
            let got = http.value(forHTTPHeaderField: name)
            let w = value as? String      // NSNull: must be absent
            if got != w { out.append("header \(name): want \(w ?? "none"), got \(got ?? "none")") }
        }
        if let b = expect["body"] as? String, String(decoding: body, as: UTF8.self) != b {
            out.append("body: want \(b.debugDescription), got \(String(decoding: body.prefix(200), as: UTF8.self).debugDescription)")
        }
        if let j = expect["json"] {
            if let got = try? JSONSerialization.jsonObject(with: body) {
                out += subset(j, got, "json")
            } else {
                out.append("body is not JSON")
            }
        }
        return out
    }

    static func subset(_ want: Any, _ got: Any, _ at: String) -> [String] {
        if let w = want as? [String: Any] {
            guard let g = got as? [String: Any] else { return ["\(at): want an object, got \(got)"] }
            return w.flatMap { k, v in g[k].map { subset(v, $0, "\(at).\(k)") } ?? ["\(at).\(k): missing"] }
        }
        if let w = want as? [Any] {
            guard let g = got as? [Any], g.count == w.count else { return ["\(at): want \(w), got \(got)"] }
            return zip(w, g).enumerated().flatMap { i, p in subset(p.0, p.1, "\(at)[\(i)]") }
        }
        return equal(want, got) ? [] : ["\(at): want \(want), got \(got)"]
    }

    /// JSON's scalars, with true and 1 kept apart (NSNumber would take them for one)
    static func equal(_ a: Any, _ b: Any) -> Bool {
        switch (a, b) {
        case (is NSNull, is NSNull): return true
        case let (x as NSNumber, y as NSNumber):
            let xb = CFGetTypeID(x) == CFBooleanGetTypeID(), yb = CFGetTypeID(y) == CFBooleanGetTypeID()
            return xb == yb && x == y
        case let (x as String, y as String): return x == y
        default: return false
        }
    }
}
