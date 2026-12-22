import Foundation
import XCTest

@testable import Push

/// A computer answering a reminder's press: the status and body it gives (0: none, it is off), and the requests it got (with their bodies)
final class StubRemind: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answer: (Int, String) = (200, #"{"ok": true}"#)
    nonisolated(unsafe) static var asked: [(String, String?, Data?)] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        // URLProtocol sees the body as a stream
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data(), buffer = [UInt8](repeating: 0, count: 1024)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(buffer, count: n) }
            stream.close()
            body = data
        }
        Self.asked.append((request.url!.path, request.value(forHTTPHeaderField: "X-Companion"), body))
        let (status, text) = Self.answer
        if status == 0 {        // no answer: the computer is off
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// A reminder's Done and Later on its notification (Nightdrive #4498)
final class RemindActionTests: XCTestCase {
    let machine = URL(string: "https://laptop.tailnet.ts.net:8443/")!
    let keys = PushKeys.generate()
    var session: URLSession!

    override func setUp() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubRemind.self]
        session = URLSession(configuration: config)
        StubRemind.answer = (200, #"{"ok": true}"#)
        StubRemind.asked = []
    }

    func open(_ json: String) throws -> PushNotice {
        let info: [AnyHashable: Any] = ["a": "addr1", "m": try webPushEncrypt(Data(json.utf8), for: keys).base64EncodedString()]
        return try XCTUnwrap(PushNotice.open(info, keys: keys))
    }

    func testAReminderWithItsIdGetsTheButtons() throws {
        let n = try open(#"{"title":"Reminder","body":"Bins out","app":"remind","remind":"r-1_a"}"#)
        XCTAssertEqual(n.message.remind, "r-1_a")
        XCTAssertEqual(n.message.category, "remind")
        XCTAssertEqual(n.info["remind"] as? String, "r-1_a")
        // What the extension left, and the payload opened in the app where it didn't run: the same reminder
        XCTAssertEqual(PushTarget(userInfo: ["notice": n.info], keys: { nil })?.remind, "r-1_a")
        let raw: [AnyHashable: Any] = ["a": "addr1",
                                       "m": try webPushEncrypt(Data(#"{"title":"R","app":"remind","remind":"r1"}"#.utf8),
                                                               for: keys).base64EncodedString()]
        XCTAssertEqual(PushTarget(userInfo: raw, keys: { self.keys })?.remind, "r1")
    }

    func testNoButtonsWithoutOne() throws {
        // An older computer's reminder (no id), a bad id, another app's
        XCTAssertNil(try open(#"{"title":"Reminder","body":"Bins out","app":"remind"}"#).message.category)
        let bad = try open(#"{"title":"Reminder","app":"remind","remind":"../x"}"#)
        XCTAssertNil(bad.message.remind)
        XCTAssertNil(bad.message.category)
        XCTAssertNil(try open(#"{"title":"T","app":"tasks","task":3,"remind":"r1"}"#).message.category)
        XCTAssertNil(PushTarget(userInfo: ["notice": ["address": "a", "remind": "a b"]], keys: { nil })?.remind)
    }

    func testTheCategory() {
        let c = RemindAction.notificationCategory
        XCTAssertEqual(c.identifier, "remind")
        XCTAssertEqual(c.actions.map(\.title), ["Done", "Later: 15 min", "Later: 1 h", "Tomorrow 9:00"])
        // none opens the app
        XCTAssertTrue(c.actions.allSatisfy { !$0.options.contains(.foreground) })
        XCTAssertEqual(RemindAction(rawValue: c.actions[2].identifier), .later60)
    }

    func testRequests() throws {
        let done = try XCTUnwrap(RemindAction.done.request(machine, id: "r1"))
        XCTAssertEqual(done.url?.absoluteString, "https://laptop.tailnet.ts.net:8443/api/remind/r1/done")
        XCTAssertEqual(done.httpMethod, "POST")
        XCTAssertEqual(done.value(forHTTPHeaderField: "X-Companion"), "1")
        XCTAssertNil(done.httpBody)
        let later = try XCTUnwrap(RemindAction.tomorrow.request(machine, id: "r1"))
        XCTAssertEqual(later.url?.path, "/api/remind/r1/later")
        let body = try JSONSerialization.jsonObject(with: try XCTUnwrap(later.httpBody)) as? [String: String]
        XCTAssertEqual(body, ["choice": "tomorrow"])
        XCTAssertEqual(RemindAction.allCases.compactMap(\.choice), ["15", "60", "tomorrow"])
        for id in ["", "a/b", "ä", String(repeating: "x", count: 65)] {
            XCTAssertNil(RemindAction.done.request(machine, id: id), id)
        }
    }

    func testSent() async throws {
        let req = try XCTUnwrap(RemindAction.later15.request(machine, id: "r1"))
        let ok = await RemindAction.send(req, session: session)
        XCTAssertEqual(ok, .taken)
        XCTAssertEqual(StubRemind.asked.first?.0, "/api/remind/r1/later")
        XCTAssertEqual(StubRemind.asked.first?.1, "1")
        XCTAssertEqual(StubRemind.asked.first?.2.flatMap { String(decoding: $0, as: UTF8.self) }, #"{"choice":"15"}"#)
        // Answered already (done on the desktop, the watch's press after the phone's): nothing to tell
        StubRemind.answer = (404, #"{"error": "No open reminder r1: done already, or never came (remind open)"}"#)
        let gone = await RemindAction.send(req, session: session)
        XCTAssertEqual(gone, .taken)
        // A Later whose timer didn't start: the computer's words
        StubRemind.answer = (500, #"{"error": "The timer didn't start: systemd-run failed"}"#)
        let failed = await RemindAction.send(req, session: session)
        XCTAssertEqual(failed, .refused("The timer didn't start: systemd-run failed"))
        // A computer without the request (404 of another kind) is told
        StubRemind.answer = (404, #"{"error": "No such request"}"#)
        let unknown = await RemindAction.send(req, session: session)
        XCTAssertEqual(unknown, .refused("No such request"))
        StubRemind.answer = (418, "")
        let other = await RemindAction.send(req, session: session)
        XCTAssertEqual(other, .refused("The computer answered 418"))
        // tailscale serve's word that Companion isn't running, and no answer at all
        StubRemind.answer = (502, "Bad gateway")
        let proxy = await RemindAction.send(req, session: session)
        XCTAssertEqual(proxy, .noAnswer)
        StubRemind.answer = (0, "")
        let off = await RemindAction.send(req, session: session)
        XCTAssertEqual(off, .noAnswer)
    }

    /// Through the Hub (Nightdrive #5734): only when the computer doesn't answer
    func testTheHubIsAskedOnlyWhenTheComputerDoesntAnswer() async throws {
        let req = try XCTUnwrap(RemindAction.done.request(machine, id: "r1"))
        let neverAsked: @Sendable () async -> Bool = { XCTFail("the Hub was asked"); return false }
        let taken = await RemindAction.answer(req, session: session, hub: neverAsked)
        XCTAssertNil(taken)
        StubRemind.answer = (500, #"{"error": "remind failed"}"#)
        let refused = await RemindAction.answer(req, session: session, hub: neverAsked)
        XCTAssertEqual(refused, "remind failed")
        StubRemind.answer = (0, "")
        let left = await RemindAction.answer(req, session: session, hub: { true })
        XCTAssertNil(left)
        let neither = await RemindAction.answer(req, session: session, hub: { false })
        XCTAssertEqual(neither, "The computer didn't answer, and the Hub didn't take it either")
        let none = await RemindAction.answer(req, session: session, hub: nil)
        XCTAssertEqual(none, "The computer didn't answer")
    }

    func testLatersTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Helsinki"))
        func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Date {
            calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
        }
        let now = at(2026, 12, 22, 23, 30)
        XCTAssertNil(RemindAction.done.later(from: now, calendar: calendar))
        XCTAssertEqual(RemindAction.later15.later(from: now, calendar: calendar), at(2026, 12, 22, 23, 45))
        XCTAssertEqual(RemindAction.later60.later(from: now, calendar: calendar), at(2026, 12, 23, 0, 30))
        XCTAssertEqual(RemindAction.tomorrow.later(from: now, calendar: calendar), at(2026, 12, 23, 9, 0))
        // Past midnight tomorrow is the day after, and 9:00 stays 9:00 over a clock change (28.3.2027)
        XCTAssertEqual(RemindAction.tomorrow.later(from: at(2026, 12, 23, 0, 10), calendar: calendar), at(2026, 12, 24, 9, 0))
        XCTAssertEqual(RemindAction.tomorrow.later(from: at(2027, 3, 27, 12, 0), calendar: calendar), at(2027, 3, 28, 9, 0))
    }

    func testTheComputersNameOnTheHub() throws {
        let n = try open(#"{"title":"Reminder","body":"Bins out","app":"remind","remind":"r1","host":"laptop-0a1b2c3d"}"#)
        XCTAssertEqual(n.message.host, "laptop-0a1b2c3d")
        let t = try XCTUnwrap(PushTarget(userInfo: ["notice": n.info], keys: { nil }))
        XCTAssertEqual([t.host, t.body], ["laptop-0a1b2c3d", "Bins out"])
        // A part of a path on the Hub: nothing else gets there
        XCTAssertNil(try open(#"{"title":"R","app":"remind","remind":"r1","host":"../push"}"#).message.host)
        XCTAssertNil(try open(#"{"title":"R","app":"remind","remind":"r1"}"#).message.host)
        XCTAssertNil(PushTarget(userInfo: ["notice": ["address": "a", "remind": "r1", "host": "a/b"]], keys: { nil })?.host)
    }

    func testTheSameReminderToldAgainReplacesTheEarlierOne() throws {
        let n = try open(#"{"title":"Reminder","body":"Bins out","app":"remind","remind":"r1"}"#)
        XCTAssertTrue(n.replaces(["notice": n.info]))
        XCTAssertFalse(n.replaces(["notice": ["address": "addr1", "remind": "r2"]]))
        XCTAssertFalse(n.replaces(["notice": ["address": "addr2", "remind": "r1"]]), "another computer's rule by the same id")
        XCTAssertFalse(n.replaces(["notice": ["address": "addr1", "task": 3]]))
        XCTAssertFalse(n.replaces([:]))
        let task = try open(#"{"title":"T","app":"tasks","task":3}"#)
        XCTAssertFalse(task.replaces(["notice": task.info]))
    }
}
