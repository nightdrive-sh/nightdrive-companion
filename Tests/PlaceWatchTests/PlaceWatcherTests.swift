import Foundation
import XCTest

@testable import PlaceWatch

/// The crossings and the lists sent to the computers, the Hub in their stead, and what stays for later (#5791)
@MainActor
final class PlaceWatcherTests: XCTestCase {
    /// A computer in memory: what it answers, and what it was told
    final class Computer: PlaceComputer, @unchecked Sendable {
        private let lock = NSLock()
        private var _replies: [PlaceReply] = [], _events: [String] = [], _lists: [[PlaceHere]] = []
        private var _answer: PlacesAnswer?, _takes = true

        /// Each event's answer in turn; the last one stays
        var replies: [PlaceReply] { get { lock.withLock { _replies } } set { lock.withLock { _replies = newValue } } }
        var events: [String] { lock.withLock { _events } }
        var lists: [[PlaceHere]] { lock.withLock { _lists } }
        var answer: PlacesAnswer? { get { lock.withLock { _answer } } set { lock.withLock { _answer = newValue } } }
        var takes: Bool { get { lock.withLock { _takes } } set { lock.withLock { _takes = newValue } } }

        func places(_ machine: URL) async -> PlacesAnswer? { answer }
        func watch(_ machine: URL, device: String, name: String, _ places: [PlaceHere]) async -> Bool {
            lock.withLock {
                _lists.append(places)
                return _takes
            }
        }
        func event(_ machine: URL, device: String, place: String, _ c: PlaceCrossing) async -> PlaceReply {
            lock.withLock {
                _events.append("\(device) \(c.event.rawValue) \(place) \(c.made) \(c.left ?? 0)")
                return _replies.count > 1 ? _replies.removeFirst() : _replies.first ?? .taken
            }
        }
        func centre(_ machine: URL, place: String, lat: Double, lon: Double) async throws -> PlaceCircle {
            PlaceCircle(lat: lat, lon: lon, radius: 150)
        }
    }

    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var _hub: [String] = []
        var disk: Data?
        var hubTakes = false
        var time = 1000
        var hub: [String] { lock.withLock { _hub } }
        func left(_ s: String) { lock.withLock { _hub.append(s) } }
    }

    let computer = Computer(), box = Box()

    func watcher(pauses: [Duration] = []) -> PlaceWatcher {
        let box = box
        return PlaceWatcher(computer: computer, name: "iPhone", load: { box.disk }, store: { box.disk = $0 },
                            hub: { to, device, c in
                                box.left("\(to.id) \(to.host) \(to.key) \(device) " + c.sorted { $0.key < $1.key }
                                    .map { "\($0.key):\($0.value.event.rawValue)@\($0.value.made)" }.joined(separator: ","))
                                return box.hubTakes
                            },
                            now: { Date(timeIntervalSince1970: TimeInterval(box.time)) }, pauses: pauses)
    }

    /// Turned on at home, with the computer told
    func atHome(pauses: [Duration] = []) async -> PlaceWatcher {
        computer.answer = PlaceWatchTests.answer(["home": home])
        let w = watcher(pauses: pauses)
        w.enable(device: "d1")
        await w.fetch([laptop])
        XCTAssertEqual(w.saw(home.id, inside: true), .first)
        await w.tell()
        return w
    }

    func testOutAndBack() async {
        let w = await atHome()
        XCTAssertEqual(computer.lists, [[PlaceHere(place: "home", here: true)]])
        XCTAssertEqual(w.saw(home.id, inside: false), .crossed)
        await w.flush()
        box.time = 5000
        XCTAssertEqual(w.saw(home.id, inside: true), .crossed)
        await w.flush()
        XCTAssertEqual(computer.events, ["d1 leave home 1000 0", "d1 arrive home 5000 1000"])
        XCTAssertEqual(w.state.waiting, [])
        XCTAssertEqual(box.hub, [])
    }

    func testTheHubWhenTheComputerDoesntAnswer() async {
        let w = await atHome()
        computer.replies = [.noAnswer]
        box.hubTakes = true
        _ = w.saw(home.id, inside: false)
        await w.flush()
        XCTAssertEqual(box.hub, ["hub-1 laptop-0a1b2c3d k1 d1 home:leave@1000"])
        XCTAssertEqual(w.state.waiting, [])
    }

    /// A computer that gave no key to sign with (an older Nightdrive) would throw it away: it waits for the computer
    func testNothingUnsignedOnTheHub() async {
        let w = await atHome()
        computer.answer = PlaceWatchTests.answer(["home": home], key: nil)
        await w.fetch([laptop])
        computer.replies = [.noAnswer]
        box.hubTakes = true
        _ = w.saw(home.id, inside: false)
        await w.flush()
        XCTAssertEqual(box.hub, [])
        XCTAssertEqual(w.state.waiting.count, 1)
    }

    /// Taken out of the app while its answer was on the way
    func testARemovedComputersAnswerIsDropped() async {
        let w = await atHome()
        w.keep([desktop])
        await w.fetch([laptop])
        XCTAssertEqual(w.state.circles, [])
        await w.fetch([desktop])
        XCTAssertEqual(w.state.circles, [home])
    }

    /// Neither answers: kept over the app's end, and sent the next time
    func testKeptUntilSomebodyAnswers() async {
        let w = await atHome()
        computer.replies = [.noAnswer]
        _ = w.saw(home.id, inside: false)
        await w.flush()
        XCTAssertEqual(w.state.waiting.count, 1)
        let next = watcher()
        XCTAssertEqual(next.state, w.state)
        computer.replies = [.taken]
        await next.flush()
        XCTAssertEqual(computer.events.last, "d1 leave home 1000 0")
        XCTAssertEqual(next.state.waiting, [])
    }

    /// The Wi-Fi goes as the user leaves home: tried again in the same half minute
    func testTriedAgainAfterAPause() async {
        let w = await atHome(pauses: [.milliseconds(10), .milliseconds(10)])
        computer.replies = [.noAnswer, .taken]
        _ = w.saw(home.id, inside: false)
        await w.flush()
        XCTAssertEqual(computer.events.count, 2)
        XCTAssertEqual(w.state.waiting, [])
    }

    func testARefusedOneIsDroppedAndAGonePlaceAskedAgain() async {
        let w = await atHome()
        computer.replies = [.refused("made: when it happened")]
        _ = w.saw(home.id, inside: false)
        await w.flush()
        XCTAssertEqual(w.state.waiting, [])
        var changed = 0
        w.circlesChanged = { changed += 1 }
        computer.replies = [.gone]
        computer.answer = PlaceWatchTests.answer(["home": nil])
        _ = w.saw(home.id, inside: true)
        await w.flush()
        XCTAssertEqual(w.state.waiting, [])
        XCTAssertEqual(w.state.circles, [])
        XCTAssertEqual(changed, 1)
        XCTAssertEqual(box.hub, [])
    }

    /// A computer that is off when the switch goes off hears it later, and only until it has
    func testOffIsToldUntilHeard() async {
        let w = await atHome()
        w.disable()
        computer.takes = false
        await w.tell()
        XCTAssertEqual(w.state.told, [laptop])
        let next = watcher()
        computer.takes = true
        await next.tell()
        XCTAssertEqual(computer.lists.last, [])
        XCTAssertEqual(next.state.told, [])
        let said = computer.lists.count
        await next.tell()
        XCTAssertEqual(computer.lists.count, said)
        XCTAssertEqual(next.saw(home.id, inside: false), .same)
    }

    func testNothingIsSentWhileOff() async {
        computer.answer = PlaceWatchTests.answer(["home": home])
        let w = watcher()
        await w.fetch([laptop])
        await w.tell()
        await w.flush()
        XCTAssertEqual(w.state.circles, [])
        XCTAssertEqual(computer.lists, [])
        XCTAssertNil(box.disk)
    }

    /// iOS starts the app before the first unlock: the state can't be read then, but is by the next crossing
    func testAStateReadableOnlyLater() async {
        _ = await atHome()
        let disk = box.disk
        box.disk = nil
        let w = watcher()
        XCTAssertFalse(w.state.enabled)
        box.disk = disk
        XCTAssertEqual(w.saw(home.id, inside: false), .crossed)
    }

    func testSetToWhereIAmNow() async throws {
        computer.answer = PlaceWatchTests.answer(["home": nil])
        let w = watcher()
        w.enable(device: "d1")
        await w.fetch([laptop])
        try await w.centre(laptop, place: "home", lat: 60.1, lon: 24.9)
        XCTAssertEqual(w.state.circles, [home])
        await w.tell()
        XCTAssertEqual(computer.lists, [[PlaceHere(place: "home", here: true)]])
    }
}
