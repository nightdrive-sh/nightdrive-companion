import CoreLocation
import XCTest

/// tools/here-sim.sh's (Nightdrive #6022): the Maps view's location button in the app's page, against Companion's demo.
/// iOS's question comes at the press, for While Using; allowed, a list open counts from the device; refused, the page
/// says so and opens iOS's Settings. Skipped unless the script sets HERE_COMPUTER.
@MainActor
final class HereUITests: XCTestCase, PushUITesting {
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let env = ProcessInfo.processInfo.environment
    let app = XCUIApplication()

    override func setUp() { continueAfterFailure = false }

    func testAllowed() throws {
        try openMaps()
        press("My location")
        answer(1)
        press("Charging points")
        said("by distance from you")
        shot("here-allowed")
        print("here-ui: found, and the list counts from it")
        // Allowed already: no question
        press("My location")
        XCTAssertFalse(springboard.alerts.firstMatch.waitForExistence(timeout: 3), "asked again")
        said("by distance from you")
    }

    func testRefused() throws {
        try openMaps()
        press("My location")
        answer(2)
        said("allowed to see your location")
        shot("here-refused")
        press("Open Settings")
        XCTAssertTrue(XCUIApplication(bundleIdentifier: "com.apple.Preferences").wait(for: .runningForeground, timeout: 15), "Settings didn't open")
        print("here-ui: refused, and Settings opened")
    }

    private func openMaps() throws {
        guard let computer = env["HERE_COMPUTER"] else { throw XCTSkip("run by tools/here-sim.sh") }
        app.resetAuthorizationStatus(for: .location)
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: 60.1699, longitude: 24.9384))    // Helsinki's middle
        app.launchArguments = ["-machine.url", computer, "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        // The microphone's and speech recognition's questions: the second button allows
        let alert = springboard.alerts.firstMatch
        for i in 0..<3 where alert.waitForExistence(timeout: i == 0 ? 10 : 3) {
            alert.buttons.element(boundBy: 1).tap()
            RunLoop.current.run(until: .now.addingTimeInterval(0.5))
        }
        press("Maps")
        let there = button("My location").waitForExistence(timeout: 30)
        if !there { shot("failed") }
        XCTAssertTrue(there, "no location button\n\(app.webViews.buttons.allElementsBoundByIndex.map(\.label))")
        RunLoop.current.run(until: .now.addingTimeInterval(4))      // the map is drawn
        XCTAssertFalse(alert.exists, "asked before the button was pressed")
    }

    /// iOS's question: Allow Once, Allow While Using App, Don't Allow
    private func answer(_ index: Int) {
        let alert = springboard.alerts.firstMatch
        if !alert.waitForExistence(timeout: 10) { shot("failed") }
        XCTAssertTrue(alert.exists, "iOS didn't ask")
        shot("here-ask")
        alert.buttons.element(boundBy: index).tap()
    }

    private func button(_ name: String) -> XCUIElement {
        // One with aria-pressed is a toggle or a switch to XCTest
        let kinds = [XCUIElement.ElementType.button, .toggle, .switch].map(\.rawValue)
        return app.webViews.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@ AND elementType IN %@", name, kinds)).firstMatch
    }
    private func press(_ name: String) {
        let b = button(name)
        for _ in 0..<4 where !(b.waitForExistence(timeout: 8) && b.isHittable) { app.swipeUp() }
        if !b.exists { shot("failed") }
        XCTAssertTrue(b.exists, "no \(name)\n\(app.debugDescription.prefix(5000))")
        b.tap()
    }
    private func said(_ words: String) {
        let text = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
        if !text.waitForExistence(timeout: 30) { shot("failed"); XCTFail("not said: \(words)") }
    }
}
