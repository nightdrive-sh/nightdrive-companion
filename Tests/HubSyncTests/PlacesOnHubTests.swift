import Foundation
import XCTest

@testable import HubSync

/// A device's comings and goings left on the Hub (Nightdrive #5791), against the real one
final class PlacesOnHubTests: XCTestCase {
    let path = "places/laptop-0a1b2c3d/d1.json"

    let key = String(repeating: "0123456789abcdef", count: 4)

    func file(_ places: [String: PlacesOnHub.Crossing]) -> PlacesOnHub { PlacesOnHub(device: "d1", places: places) }

    func client(_ hub: TestHub) async throws -> HubClient {
        HubClient(base: hub.url, server: try await hub.client.info().server)
    }

    func there(_ hub: TestHub) async throws -> NSDictionary? {
        try JSONSerialization.jsonObject(with: await hub.get(path, collection: "remind").body) as? NSDictionary
    }

    /// As it is on the Hub, signed
    func there(_ place: String, _ event: String, _ made: Int, _ left: Int? = nil) -> NSDictionary {
        let mac = PlacesOnHub.mac(key: key, device: "d1", place: place, .init(event: event, made: made, left: left))
        let d: NSMutableDictionary = ["event": event, "made": made, "mac": mac ?? ""]
        if let left { d["left"] = left }
        return d
    }

    /// The same key, crossings and signatures as in Nightdrive's config/hypr/scripts/place_phone_test.py: the computer
    /// throws away what it signs otherwise
    func testTheComputersSignature() {
        func mac(_ key: String, _ place: String, _ c: PlacesOnHub.Crossing) -> String? {
            PlacesOnHub.mac(key: key, device: "phone-1", place: place, c)
        }
        XCTAssertEqual(mac(key, "Mökki", .init(event: "arrive", made: 1_798_000_200, left: 1_797_996_600)),
                       "30713cf1afbd5f104b73b7b03bb6860e5347da4d1ef505fef54eccd2ad741621")
        XCTAssertEqual(mac(key, "home", .init(event: "leave", made: 1_798_000_200)),
                       "bab57afb96fabf3b71ea7672ba6822dc820983da03dff9cdf9e23647aa2b12c8")
        for bad in ["", "0123", String(repeating: "g", count: 64), String(repeating: "ä", count: 32)] {
            XCTAssertNil(mac(bad, "home", .init(event: "leave", made: 1)))
            XCTAssertNil(file(["home": .init(event: "leave", made: 1)]).signed(with: bad), "never unsigned")
        }
    }

    /// What somebody else wrote there doesn't stay over this device's own crossing
    func testAForgedOneIsNotKept() throws {
        let mine = try XCTUnwrap(file(["home": .init(event: "leave", made: 100)]).signed(with: key))
        let real = try XCTUnwrap(file(["gym": .init(event: "arrive", made: 50)]).signed(with: key))
        var forged = real
        forged.places["home"] = .init(event: "arrive", made: 900)
        forged.places["work"] = .init(event: "arrive", made: 900, mac: real.places["gym"]?.mac)
        let got = mine.over(forged, key: key)
        XCTAssertEqual(got.places, ["home": mine.places["home"], "gym": real.places["gym"]].compactMapValues { $0 })
    }

    func testAsTheComputerReadsIt() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        try await file(["home": .init(event: "arrive", made: 300, left: 100)]).send(to: client(hub), host: "laptop-0a1b2c3d", key: key)
        let got = try await there(hub)
        XCTAssertEqual(got, ["device": "d1", "places": ["home": there("home", "arrive", 300, 100)]])
    }

    /// One the computer hasn't done yet stays beside the new one; after the computer took the file away, only the new
    func testOverWhatWaitsThere() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        let c = try await client(hub)
        try await file(["home": .init(event: "leave", made: 100), "work": .init(event: "arrive", made: 500)]).send(to: c, host: "laptop-0a1b2c3d", key: key)
        try await file(["home": .init(event: "arrive", made: 300, left: 100), "work": .init(event: "leave", made: 400)])
            .send(to: c, host: "laptop-0a1b2c3d", key: key)
        try await file(["gym": .init(event: "arrive", made: 600)]).send(to: c, host: "laptop-0a1b2c3d", key: key)
        var got = try await there(hub)
        XCTAssertEqual(got?["places"] as? NSDictionary, ["home": there("home", "arrive", 300, 100),
                                                        "work": there("work", "arrive", 500),
                                                        "gym": there("gym", "arrive", 600)])
        let version = try await hub.get(path, collection: "remind").version
        _ = try await hub.client.delete("remind", path, base: version)
        try await file(["home": .init(event: "leave", made: 700)]).send(to: c, host: "laptop-0a1b2c3d", key: key)
        got = try await there(hub)
        XCTAssertEqual(got?["places"] as? NSDictionary, ["home": there("home", "leave", 700)])
    }

    func testOnlyToTheComputersHub() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        do {
            try await file(["home": .init(event: "leave", made: 1)]).send(to: HubClient(base: hub.url, server: "another"), host: "laptop-0a1b2c3d", key: key)
            XCTFail("left where nobody reads it")
        } catch HubProblem.serverChanged {}
        do {
            try await file(["home": .init(event: "leave", made: 1)]).send(to: client(hub), host: "../push", key: key)
            XCTFail("a path of the computer's choosing")
        } catch HubProblem.hub(_, "bad_name", _) {}
        let got = try await hub.get(path, collection: "remind")
        XCTAssertEqual(got.version, 0)
    }
}
