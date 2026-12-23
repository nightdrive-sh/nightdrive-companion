import XCTest

/// tools/demo-sim.sh's done-when of Nightdrive #5770: on a clean install, "Try the demo" on the computers' screen opens
/// the demo's home, not "Can't reach demo.nightdrive.invalid". The page's copy is synced from DemoProtocol then, by
/// WebCopy's own session, which must know it: an app that already has the demo's copy would open even when it doesn't,
/// so the script runs this on a simulator made for it. Skipped unless the script sets DEMO_CLEAN.
@MainActor
final class DemoUITests: XCTestCase {
    let env = ProcessInfo.processInfo.environment

    override func setUp() { continueAfterFailure = false }

    func testTryTheDemoOpensItsHomeOnACleanInstall() throws {
        guard env["DEMO_CLEAN"] != nil else { throw XCTSkip("run by tools/demo-sim.sh") }
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let demo = app.buttons["Try the demo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 20), "no Try the demo: not a clean install?")
        if !demo.isHittable { app.swipeUp() }       // under the keyboard on a small screen
        demo.tap()

        // The home's Tasks tile, or the screen that says the computer can't be reached, whichever comes
        let tile = app.webViews.firstMatch.buttons["Tasks"]
        let unreachable = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH \"Can't reach\"")).firstMatch
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let end = Date.now.addingTimeInterval(40)
        while !tile.exists, !unreachable.exists, Date.now < end {
            // The microphone's and speech recognition's questions, over the page: Don't Allow
            let alert = springboard.alerts.firstMatch
            if alert.exists { alert.buttons.element(boundBy: 0).tap() }
            RunLoop.current.run(until: .now.addingTimeInterval(0.3))
        }
        // The tile is in the accessibility tree before its first frame is drawn: up to 10 s for it to be on the screen
        var screen = XCUIScreen.main.screenshot()
        let drawn = Date.now.addingTimeInterval(10)
        while StartUITests.spread(screen.image) <= 5, Date.now < drawn {
            RunLoop.current.run(until: .now.addingTimeInterval(0.3))
            screen = XCUIScreen.main.screenshot()
        }
        RunLoop.current.run(until: .now.addingTimeInterval(1))      // its fade in
        screen = XCUIScreen.main.screenshot()
        let shot = XCTAttachment(screenshot: screen)
        shot.name = "demo"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertFalse(unreachable.exists, unreachable.exists ? unreachable.label : "")
        XCTAssertTrue(tile.exists, "no Tasks tile on the demo's home")
        XCTAssertGreaterThan(StartUITests.spread(screen.image), 5, "the demo's home isn't drawn: a blank screen")
    }
}
