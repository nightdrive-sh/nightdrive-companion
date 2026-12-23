import Foundation
import XCTest

@testable import PlaceWatch

/// A computer's answer (status 0: none, it is off) and the last request it got
final class StubPlaces: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answer: (Int, String) = (200, "{}")
    nonisolated(unsafe) static var asked: (method: String, path: String, header: String?, body: String)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {      // URLProtocol sees the body as a stream
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 1024)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { body.append(buffer, count: n) }
            stream.close()
        }
        Self.asked = (request.httpMethod ?? "", request.url!.path, request.value(forHTTPHeaderField: "X-Companion"),
                      String(decoding: body, as: UTF8.self))
        let (status, text) = Self.answer
        if status == 0 { client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                                              headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// The requests of protocol.md › Places, and what their answers mean
final class PlaceComputerTests: XCTestCase {
    var computer: HTTPPlaceComputer!

    override func setUp() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubPlaces.self]
        computer = HTTPPlaceComputer(session: URLSession(configuration: config))
        StubPlaces.asked = nil
    }

    func body() throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(StubPlaces.asked).body.utf8)) as? NSDictionary)
    }

    func testTheList() async {
        StubPlaces.answer = (200, #"{"host": "laptop-0a1b2c3d", "hub": null, "key": "k1", "places": [{"place": "home", "centre": {"lat": 60.1, "lon": 24.9, "radius": 150}}, {"place": "work", "centre": null}]}"#)
        let got = await computer.places(laptop)
        XCTAssertEqual(got, answer(["home": home, "work": nil], hub: nil))
        XCTAssertEqual(StubPlaces.asked?.path, "/api/places")
        StubPlaces.answer = (404, #"{"error": "No such request"}"#)
        let old = await computer.places(laptop)
        XCTAssertEqual(old, PlacesAnswer.none)
        for off in [0, 403, 500, 502] {
            StubPlaces.answer = (off, "")
            let none = await computer.places(laptop)
            XCTAssertNil(none, "\(off): the last answer stays")
        }
    }

    func testACrossing() async throws {
        StubPlaces.answer = (200, #"{"ok": true, "told": false}"#)
        let known = await computer.event(laptop, device: "d1", place: "home", PlaceCrossing(event: .arrive, made: 200, left: 100))
        XCTAssertEqual(known, .taken, "told: false is no error")
        XCTAssertEqual(StubPlaces.asked?.header, "1")
        XCTAssertEqual(StubPlaces.asked?.path, "/api/places/event")
        XCTAssertEqual(try body(), ["device": "d1", "place": "home", "event": "arrive", "made": 200, "left": 100])
        let replies: [(Int, PlaceReply)] = [(400, .refused("why")), (404, .gone), (403, .noAnswer), (500, .noAnswer), (502, .noAnswer), (0, .noAnswer)]
        for (status, reply) in replies {
            StubPlaces.answer = (status, #"{"error": "why"}"#)
            let got = await computer.event(laptop, device: "d1", place: "home", PlaceCrossing(event: .leave, made: 1))
            XCTAssertEqual(got, reply, "\(status)")
        }
        XCTAssertNil(try body()["left"])
    }

    func testWhatIsWatched() async throws {
        StubPlaces.answer = (200, #"{"ok": true, "watching": ["home"]}"#)
        let ok = await computer.watch(laptop, device: "d1", name: "iPhone", [PlaceHere(place: "home", here: true)])
        XCTAssertTrue(ok)
        XCTAssertEqual(try body(), ["device": "d1", "name": "iPhone", "places": [["place": "home", "here": true]]])
    }

    func testACentre() async throws {
        StubPlaces.answer = (200, #"{"ok": true, "place": "home", "centre": {"lat": 60.1, "lon": 24.9, "radius": 150}, "created": false}"#)
        let circle = try await computer.centre(laptop, place: "home", lat: 60.1, lon: 24.9)
        XCTAssertEqual(circle, home)
        XCTAssertEqual(try body(), ["place": "home", "lat": 60.1, "lon": 24.9])
        for (answer, words) in [((400, #"{"error": "radius: 50 to 5000 m"}"#), "radius: 50 to 5000 m"),
                                ((0, ""), "The computer didn't answer."), ((502, ""), "The computer answered 502.")] {
            StubPlaces.answer = answer
            do {
                _ = try await computer.centre(laptop, place: "home", lat: 1, lon: 1)
                XCTFail("set")
            } catch let p as PlaceProblem { XCTAssertEqual(p.words, words) }
        }
    }
}
