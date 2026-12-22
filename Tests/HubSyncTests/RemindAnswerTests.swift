import Foundation
import XCTest

@testable import HubSync

/// A reminder's Done and Later left on the Hub (Nightdrive #5734), against the real one
final class RemindAnswerTests: XCTestCase {
    let host = "laptop-0a1b2c3d"
    let path = "answers/laptop-0a1b2c3d/r1.json"
    let made = Date(timeIntervalSince1970: 1_797_999_300.7)

    func json(_ hub: TestHub) async throws -> [String: AnyHashable]? {
        let st = try await hub.get(path, collection: "remind")
        return try JSONSerialization.jsonObject(with: st.body) as? [String: AnyHashable]
    }

    func on(_ hub: TestHub, _ service: String? = nil, on: Bool = true) async throws {
        let id = try await hub.client.info().server ?? ""
        _ = try await hub.put("service.json", #"{"on": \#(on), "hub": "\#(service ?? id)", "service": "s"}"#, base: 0,
                              collection: "remind")
    }

    /// No service, one turned off, another Hub's: nothing is written where nobody would read it
    func testOnlyWhereTheRemindersAreOn() async throws {
        for (service, isOn) in [(nil, nil), (nil, false), ("another", true)] as [(String?, Bool?)] {
            let hub = try TestHub()
            defer { hub.stop() }
            if let isOn { try await on(hub, service, on: isOn) }
            do {
                try await RemindAnswer(id: "r1", later: nil, message: "Tea", made: made).send(to: hub.client, host: host)
                XCTFail("sent where nobody reads it")
            } catch HubProblem.hub(_, "no_service", _) {}
            let there = try await hub.get(path, collection: "remind")
            XCTAssertEqual(there.version, 0)
        }
    }

    func testDoneAndLaterAsTheComputerReadsThem() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        try await on(hub)
        try await RemindAnswer(id: "r1", later: nil, message: "Tea", made: made).send(to: hub.client, host: host)
        let done = try await json(hub)
        XCTAssertEqual(done, ["id": "r1", "action": "done", "message": "Tea", "made": 1_797_999_300])
        // Told again and put off: over the answer there
        let press = made.addingTimeInterval(60)
        try await RemindAnswer(id: "r1", later: press.addingTimeInterval(900), message: "Tea", made: press)
            .send(to: hub.client, host: host)
        let later = try await json(hub)
        XCTAssertEqual(later, ["id": "r1", "action": "later", "message": "Tea", "made": 1_797_999_360, "at": 1_798_000_260])
    }

    func testANewerAnswerStays() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        try await on(hub)
        _ = try await hub.put(path, #"{"id": "r1", "action": "done", "made": 1797999400.5}"#, base: 0, collection: "remind")
        try await RemindAnswer(id: "r1", later: made.addingTimeInterval(900), message: "Tea", made: made)
            .send(to: hub.client, host: host)
        let there = try await json(hub)
        XCTAssertEqual(there?["action"], "done")
    }

    /// The computer did an earlier one and took it away; and a file that isn't an answer holds nothing up
    func testOverADeletedAndABrokenOne() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        try await on(hub)
        let v = try await hub.put(path, #"{"made": 99999999999}"#, base: 0, collection: "remind")
        _ = try await hub.client.delete("remind", path, base: v)
        try await RemindAnswer(id: "r1", later: nil, message: "Tea", made: made).send(to: hub.client, host: host)
        var there = try await json(hub)
        XCTAssertEqual(there?["action"], "done")
        let now = try await hub.get(path, collection: "remind").version
        _ = try await hub.put(path, "not JSON", base: now, collection: "remind")
        try await RemindAnswer(id: "r1", later: nil, message: "Tea", made: made).send(to: hub.client, host: host)
        there = try await json(hub)
        XCTAssertEqual(there?["made"], 1_797_999_300)
    }

    func testAHubOutOfReachIsAnError() async throws {
        let hub = try TestHub()
        let client = hub.client
        hub.stop()
        do {
            try await RemindAnswer(id: "r1", later: nil, message: "Tea", made: made).send(to: client, host: host)
            XCTFail("sent to nobody")
        } catch HubProblem.offline {}
    }
}
