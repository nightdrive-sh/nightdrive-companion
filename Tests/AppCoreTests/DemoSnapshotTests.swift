import Foundation
import XCTest

@testable import AppCore

/// The demo's computer (#4996): the rules DemoProtocol answers by, the same cases as Nightdrive's
/// config/companion/lib/demosnap_test.py, and the snapshot in the app read whole.
final class DemoSnapshotTests: XCTestCase {
    func testDatesMoveByWholeDays() throws {
        let text = #"{"today": "2026-12-14", "due": "2026-12-31T09:00", "at": "2026-11-20T10:15:00+02:00", "title": "2026-12-14 notes"}"#
        let got = try object(DemoSnapshot.shift(text, days: 3, ms: 0))
        XCTAssertEqual(got["today"] as? String, "2026-12-17")
        XCTAssertEqual(got["due"] as? String, "2027-01-03T09:00")
        XCTAssertEqual(got["at"] as? String, "2026-11-23T10:15:00+02:00")
        XCTAssertEqual(got["title"] as? String, "2026-12-14 notes")     // a date inside a title stays
    }

    func testEpochSecondsAndMsMoveByTheTimeSince() throws {
        let text = #"{"started": 1797270057.4740415, "at": 1797273638232, "volume": 42, "uri": "spotify:track:1797270057", "n": [1797270000, 5]}"#
        let got = try object(DemoSnapshot.shift(text, days: 0, ms: 86_400_000))
        XCTAssertEqual(got["started"] as? Double ?? 0, 1797270057.4740415 + 86400, accuracy: 0.001)
        XCTAssertEqual((got["at"] as? NSNumber)?.int64Value, 1797273638232 + 86_400_000)
        XCTAssertEqual((got["n"] as? [NSNumber])?.map(\.int64Value), [1797270000 + 86400, 5])
        XCTAssertEqual((got["volume"] as? NSNumber)?.intValue, 42)
        XCTAssertEqual(got["uri"] as? String, "spotify:track:1797270057")
    }

    func testOpenedDaysLaterTodayIsToday() throws {
        let recorded: Int64 = 1_797_000_000_000
        let snap = try DemoSnapshot(data: Data("""
            {"format": 1, "recorded": \(recorded), "today": "\(day(recorded))", "state": "{\\"at\\": \(recorded)}",
             "answers": {"/api/tasks": {"status": 200, "headers": {"Content-Type": "application/json"},
                                        "text": "{\\"today\\": \\"\(day(recorded))\\"}"}}}
            """.utf8))
        let later = recorded + 3 * 86_400_000
        let now = Date(timeIntervalSince1970: TimeInterval(later) / 1000)
        let a = snap.answer(method: "GET", path: "/api/tasks", query: "since=x", now: now)
        XCTAssertEqual(try object(String(decoding: a.body, as: UTF8.self))["today"] as? String, day(later))
        let event = String(decoding: snap.stateEvent(now: now), as: UTF8.self)
        XCTAssertTrue(event.hasPrefix("event: state\ndata: "))
        let state = try object(String(event.dropFirst("event: state\ndata: ".count)))
        XCTAssertEqual((state["at"] as? NSNumber)?.int64Value, later)
    }

    /// The snapshot the app has: the page whole for its copy, a POST refused with the words the page shows, a list
    /// with its ?since= and a note by its encoded id
    func testTheAppsSnapshot() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Nightdrive/Demo/companion-demo.json")
        let snap = try DemoSnapshot(data: Data(contentsOf: file))
        let now = Date()
        let manifest = snap.answer(method: "GET", path: "/api/app/manifest", query: nil, now: now)
        XCTAssertEqual(manifest.status, 200)
        let files = try XCTUnwrap(try object(String(decoding: manifest.body, as: UTF8.self))["files"] as? [String: Any])
        XCTAssertNotNil(files["index.html"])
        for name in files.keys {
            XCTAssertEqual(snap.answer(method: "GET", path: "/" + name, query: nil, now: now).status, 200, name)
        }
        let post = snap.answer(method: "POST", path: "/api/send", query: nil, now: now)
        XCTAssertEqual(post.status, 409)
        XCTAssertEqual(try object(String(decoding: post.body, as: UTF8.self))["error"] as? String, DemoSnapshot.denied)
        XCTAssertEqual(snap.answer(method: "GET", path: "/api/tasks", query: "since=0123", now: now).status, 200)
        XCTAssertEqual(snap.answer(method: "HEAD", path: "/", query: nil, now: now).status, 200)
        XCTAssertEqual(snap.answer(method: "GET", path: "/api/notes/note", query: "id=Work%2FRelease%200.7.md",
                                   now: now).status, 200)
        XCTAssertEqual(snap.answer(method: "GET", path: "/api/nothing", query: nil, now: now).status, 404)
        XCTAssertTrue(DemoSnapshot.isDemo(DemoSnapshot.url))
        XCTAssertEqual(try Machine.address(from: DemoSnapshot.url.absoluteString).get(), DemoSnapshot.url)
    }

    private func object(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    /// An epoch ms's day, here
    private func day(_ ms: Int64) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000))
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
}
