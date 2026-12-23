import CoreLocation
import XCTest

/// tools/places-sim.sh's route (Nightdrive #5791), the device moved with XCUITest's simulated location: the switch
/// turned on in the app (iOS asks, Always allowed), home set to where the device is, then home → away → home with the
/// app in the background, and the reminder for arriving home has come on the test computer (tools/places-computer.py,
/// its reminders, bus and Hub client real). Then the same with the computer not answering: the crossings go by the
/// Hub, and the reminder comes once the computer is back. Last, a crossing with the app ended, and the switch off.
/// Skipped unless the script sets PLACES_COMPUTER.
@MainActor
final class PlacesUITests: XCTestCase, PushUITesting {
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let env = ProcessInfo.processInfo.environment
    let app = XCUIApplication()
    var computer = ""

    /// Made up, in the middle of a lake; away is 5 km north
    let home = CLLocation(latitude: 61.5000, longitude: 25.5000)
    let away = CLLocation(latitude: 61.5450, longitude: 25.5000)

    override func setUp() { continueAfterFailure = false }

    func testHomeAwayHome() throws {
        guard let c = env["PLACES_COMPUTER"], let hub = env["PLACES_HUB"] else { throw XCTSkip("run by tools/places-sim.sh") }
        computer = c
        at(home)
        app.launchArguments = ["-machine.url", computer, "-hub.url", hub, "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        allow(first: 10)
        openSettings()
        let toggle = app.switches["Tell when I arrive or leave"]
        reveal(toggle)
        XCTAssertEqual(toggle.value as? String, "0", "it must be off until the user turns it on")
        shot("off")
        flip(toggle)
        // Allow While Using App, then Change to Always Allow: each the second button, in the simulator's own language
        for name in ["using", "always"] {
            let alert = springboard.alerts.firstMatch
            if !alert.waitForExistence(timeout: 10) { shot("failed") }
            XCTAssertTrue(alert.exists, "iOS didn't ask: \(name)")
            shot("ask-\(name)")
            alert.buttons.element(boundBy: 1).tap()
            RunLoop.current.run(until: .now.addingTimeInterval(1))
        }
        let here = app.buttons["Set Home to where I am now"]
        XCTAssertTrue(here.waitForExistence(timeout: 15), "no Home in the list")
        reveal(here)
        here.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS \"You're here\"")).firstMatch
            .waitForExistence(timeout: 20), "home wasn't set")
        shot("on")
        until("the watch", 20) { self.said("watch").last?["places"] as? [NSDictionary] == [["place": "home", "here": true]] }

        // Away and back with the app in the background
        call(computer, "POST", "mock/remind", ["text": "Dishwasher on"])
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(springboard.wait(for: .runningForeground, timeout: 5))
        awayAndBack { until("the leaving", 90) { self.events().last == "leave" } }
        until("the arrival", 90) { self.events().last == "arrive" }
        until("the reminder", 20) { self.came().contains("Dishwasher on") }
        XCTAssertNotEqual(app.state, .runningForeground, "a crossing opened the app")
        print("places-ui: the reminder came with the computer on")

        // With the computer off, by the Hub
        call(computer, "POST", "mock/remind", ["text": "Ham in the oven"])
        call(computer, "POST", "mock/down", ["down": true])
        let before = events().count
        awayAndBack { until("the leaving on the Hub", 90) { self.onHub() == "leave" } }
        until("the arrival on the Hub", 90) { self.onHub() == "arrive" }
        XCTAssertEqual(events().count, before, "the computer was off")
        call(computer, "POST", "mock/down", ["down": false])
        call(computer, "POST", "mock/sync", [:])
        until("the reminder through the Hub", 20) { self.came().contains("Ham in the oven") }
        print("places-ui: the reminder came through the Hub")

        // iOS starts the ended app for a crossing
        app.terminate()
        at(away)
        until("the leaving with the app ended", 90) { self.events().last == "leave" }
        print("places-ui: a crossing started the ended app")

        // Off: the computer hears that nothing is watched
        app.launch()
        openSettings()
        reveal(toggle)
        flip(toggle)
        until("the end of the watch", 20) { (self.said("watch").last?["places"] as? [Any])?.isEmpty == true }
        XCTAssertFalse(here.exists)
        print("places-ui: off")
    }

    /// Out of the circle, long enough for an arrival to count, and back
    func awayAndBack(_ left: () -> Void) {
        at(away)
        left()
        RunLoop.current.run(until: .now.addingTimeInterval(TimeInterval(env["PLACES_AWAY"] ?? "")! + 2))
        at(home)
    }

    func at(_ place: CLLocation) { XCUIDevice.shared.location = XCUILocation(location: place) }

    // MARK: The test computer's word

    func state() -> [String: Any] { call(computer, "GET", "mock/state") ?? [:] }
    func said(_ what: String) -> [[String: Any]] {
        (state()["said"] as? [[String: Any]] ?? []).filter { ($0["args"] as? [String])?.last == what }
            .compactMap { $0["given"] as? [String: Any] }
    }
    func events() -> [String] { said("event").compactMap { $0["event"] as? String } }
    func onHub() -> String? { (state()["left"] as? [String: String])?["home"] }
    func came() -> [String] { state()["came"] as? [String] ?? [] }

    func until(_ what: String, _ seconds: TimeInterval, _ met: () -> Bool) {
        let end = Date.now.addingTimeInterval(seconds)
        while !met() {
            guard Date.now < end else { return XCTFail("\(what) never came: \(state())") }
            RunLoop.current.run(until: .now.addingTimeInterval(1))
        }
    }

    // MARK: The screen

    /// The page's questions (the microphone, speech recognition): the second button allows
    func allow(first: TimeInterval) {
        let alert = springboard.alerts.firstMatch
        var asked = 0
        while asked < 3, alert.waitForExistence(timeout: asked == 0 ? first : 3) {
            alert.buttons.element(boundBy: 1).tap()
            asked += 1
            RunLoop.current.run(until: .now.addingTimeInterval(0.5))
        }
    }

    /// The computers' screen, opened from the page: its top bar's logo and computer name (bridge 3)
    func openSettings() {
        let logo = app.webViews.images["Nightdrive"].firstMatch
        XCTAssertTrue(logo.waitForExistence(timeout: 30), "no page")
        let screen = app.navigationBars["Nightdrive"]
        for _ in 0..<8 where !screen.exists {       // the page listens a moment after it is drawn
            // A question that came late, over the page. A tap at the logo's place: to XCTest the image itself isn't
            // hittable, as the bar around it takes the touch
            let alert = springboard.alerts.firstMatch
            if alert.exists { alert.buttons.element(boundBy: 1).tap() }
            logo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = screen.waitForExistence(timeout: 3)
        }
        if !screen.exists { shot("failed") }
        XCTAssertTrue(screen.exists, "the computers' screen didn't open")
    }

    /// The switch itself: a tap on the middle of its row does nothing
    func flip(_ toggle: XCUIElement) {
        let knob = toggle.switches.firstMatch
        if knob.exists { knob.tap() } else { toggle.tap() }
    }

    func reveal(_ element: XCUIElement) {
        for _ in 0..<5 where !(element.exists && element.isHittable) { app.swipeUp() }
        if !element.waitForExistence(timeout: 5) {
            shot("failed")
            XCTFail("not on the screen: \(element)\n\(app.debugDescription.prefix(6000))")
        }
    }
}
