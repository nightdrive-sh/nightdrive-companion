import Foundation
import XCTest

@testable import HubSync

/// A device's comings and goings left on the Hub (Nightdrive #5791), against the real one
final class PlacesOnHubTests: XCTestCase {
    let path = "places/laptop-0a1b2c3d/d1.json"

    func file(_ places: [String: PlacesOnHub.Crossing]) -> PlacesOnHub { PlacesOnHub(device: "d1", places: places) }

    func client(_ hub: TestHub) async throws -> HubClient {
        HubClient(base: hub.url, server: try await hub.client.info().server)
    }

    func there(_ hub: TestHub) async throws -> NSDictionary? {
        try JSONSerialization.jsonObject(with: await hub.get(path, collection: "remind").body) as? NSDictionary
    }

    func testAsTheComputerReadsIt() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        try await file(["home": .init(event: "arrive", made: 300, left: 100)]).send(to: client(hub), host: "laptop-0a1b2c3d")
        let got = try await there(hub)
        XCTAssertEqual(got, ["device": "d1", "places": ["home": ["event": "arrive", "made": 300, "left": 100]]])
    }

    /// One the computer hasn't done yet stays beside the new one; after the computer took the file away, only the new
    func testOverWhatWaitsThere() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        let c = try await client(hub)
        try await file(["home": .init(event: "leave", made: 100), "work": .init(event: "arrive", made: 500)]).send(to: c, host: "laptop-0a1b2c3d")
        try await file(["home": .init(event: "arrive", made: 300, left: 100), "work": .init(event: "leave", made: 400)])
            .send(to: c, host: "laptop-0a1b2c3d")
        try await file(["gym": .init(event: "arrive", made: 600)]).send(to: c, host: "laptop-0a1b2c3d")
        var got = try await there(hub)
        XCTAssertEqual(got?["places"] as? NSDictionary, ["home": ["event": "arrive", "made": 300, "left": 100],
                                                        "work": ["event": "arrive", "made": 500],
                                                        "gym": ["event": "arrive", "made": 600]])
        let version = try await hub.get(path, collection: "remind").version
        _ = try await hub.client.delete("remind", path, base: version)
        try await file(["home": .init(event: "leave", made: 700)]).send(to: c, host: "laptop-0a1b2c3d")
        got = try await there(hub)
        XCTAssertEqual(got?["places"] as? NSDictionary, ["home": ["event": "leave", "made": 700]])
    }

    func testOnlyToTheComputersHub() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        do {
            try await file(["home": .init(event: "leave", made: 1)]).send(to: HubClient(base: hub.url, server: "another"), host: "laptop-0a1b2c3d")
            XCTFail("left where nobody reads it")
        } catch HubProblem.serverChanged {}
        do {
            try await file(["home": .init(event: "leave", made: 1)]).send(to: client(hub), host: "../push")
            XCTFail("a path of the computer's choosing")
        } catch HubProblem.hub(_, "bad_name", _) {}
        let got = try await hub.get(path, collection: "remind")
        XCTAssertEqual(got.version, 0)
    }
}
