import Foundation
import XCTest

@testable import PlaceWatch

let laptop = URL(string: "https://laptop.tailnet.ts.net:8443/")!
let desktop = URL(string: "https://desktop.tailnet.ts.net:8443/")!
let home = PlaceCircle(lat: 60.1, lon: 24.9, radius: 150)
let work = PlaceCircle(lat: 60.2, lon: 24.8, radius: 200)

func answer(_ places: [String: PlaceCircle?], host: String = "laptop-0a1b2c3d", hub: String? = "hub-1", key: String? = "k1") -> PlacesAnswer {
    PlacesAnswer(host: host, hub: hub, places: places.sorted { $0.key < $1.key }.map { WatchedPlace(place: $0.key, centre: $0.value) }, key: key)
}

/// The rules of the places this device comes to and leaves (Nightdrive #5791)
final class PlaceWatchStateTests: XCTestCase {
    func watching(_ places: [String: PlaceCircle?] = ["home": home, "work": work, "cafe": nil]) -> PlaceWatchState {
        var s = PlaceWatchState(enabled: true, device: "d1")
        s.answered(laptop, answer(places))
        return s
    }

    func testWhereItIsAtFirstIsNoCrossing() {
        var s = watching()
        XCTAssertEqual(s.circles, [home, work])
        XCTAssertNil(s.list(for: laptop), "nothing is known yet: an empty list would say nothing is watched")
        XCTAssertEqual(s.saw(home.id, inside: true, at: 100), .first)
        XCTAssertEqual(s.saw(home.id, inside: true, at: 101), .same)
        XCTAssertEqual(s.list(for: laptop), [PlaceHere(place: "home", here: true)])
        XCTAssertEqual(s.waiting, [])
    }

    /// Only the sizes Nightdrive allows: a circle of a few metres would tell where in the house the device is
    func testACirclesSize() {
        for (radius, ok) in [(49.0, false), (50, true), (5000, true), (5001, false), (.nan, false), (.infinity, false)] {
            XCTAssertEqual(PlaceCircle(lat: 60, lon: 25, radius: radius).isValid, ok, "\(radius)")
        }
    }

    func testHomeAwayHome() {
        var s = watching()
        _ = s.saw(home.id, inside: true, at: 100)
        XCTAssertEqual(s.saw(home.id, inside: false, at: 200), .crossed)
        XCTAssertEqual(s.waiting.map(\.crossing), [PlaceCrossing(event: .leave, made: 200)])
        XCTAssertEqual(s.saw(home.id, inside: true, at: 4000), .crossed)
        // Only the latest is kept, and it knows when the device went
        XCTAssertEqual(s.waiting, [.init(machine: laptop, place: "home", crossing: PlaceCrossing(event: .arrive, made: 4000, left: 200))])
    }

    func testAnArrivalFromUnknownDoesntSayWhenItLeft() {
        var s = watching()
        _ = s.saw(home.id, inside: false, at: 100)
        _ = s.saw(home.id, inside: true, at: 200)
        XCTAssertEqual(s.waiting.map(\.crossing), [PlaceCrossing(event: .arrive, made: 200)])
    }

    func testTwoComputersWithTheSameCircle() {
        var s = watching(["home": home])
        s.answered(desktop, answer(["koti": home], host: "desktop-1"))
        XCTAssertEqual(s.circles, [home])
        _ = s.saw(home.id, inside: true, at: 1)
        _ = s.saw(home.id, inside: false, at: 2)
        XCTAssertEqual(s.waiting.map(\.machine), [laptop, desktop])
        XCTAssertEqual(s.waiting.map(\.place), ["home", "koti"])
        s.keep([desktop])
        XCTAssertEqual(s.waiting.map(\.machine), [desktop])
        XCTAssertEqual(s.seen[home.id]?.inside, false, "still the other computer's circle")
    }

    func testAMovedCircleStartsAnew() {
        var s = watching(["home": home])
        _ = s.saw(home.id, inside: true, at: 1)
        _ = s.saw(home.id, inside: false, at: 2)
        s.answered(laptop, answer(["home": home]))
        XCTAssertEqual(s.waiting.count, 1, "the same circle: its crossing still waits")
        s.answered(laptop, answer(["home": work]))
        XCTAssertEqual(s.waiting, [])
        XCTAssertEqual(s.seen, [:])
        XCTAssertEqual(s.saw(home.id, inside: true, at: 3), .same, "a circle no longer watched")
    }

    func testSetToWhereIAmNow() {
        var s = watching(["home": nil])
        XCTAssertEqual(s.list(for: laptop), [])
        s.centred(laptop, "home", home)
        XCTAssertEqual(s.list(for: laptop), [PlaceHere(place: "home", here: true)])
        XCTAssertEqual(s.saw(home.id, inside: true, at: 5), .same)
        XCTAssertEqual(s.waiting, [])
    }

    func testOffNothingIsKeptOrSeen() {
        var s = watching()
        _ = s.saw(home.id, inside: true, at: 1)
        _ = s.saw(home.id, inside: false, at: 2)
        s.stop()
        XCTAssertEqual(s.circles, [])
        XCTAssertEqual(s.list(for: laptop), [])
        XCTAssertEqual(s.waiting, [])
        XCTAssertEqual(PlaceWatchState().enabled, false, "off until it is turned on")
    }

    func testAtMostWhatIOSWatches() {
        let many = Dictionary(uniqueKeysWithValues: (0..<25).map { ("p\($0)", PlaceCircle(lat: Double($0), lon: 0, radius: 100) as PlaceCircle?) })
        var s = watching(many)
        XCTAssertEqual(s.circles.count, 20)
        for c in s.circles { _ = s.saw(c.id, inside: false, at: 1) }
        XCTAssertEqual(s.list(for: laptop)?.count, 20, "what isn't watched isn't said to be")
        XCTAssertEqual(watching(["odd": PlaceCircle(lat: 91, lon: 0, radius: 100)]).circles, [])
    }
}
