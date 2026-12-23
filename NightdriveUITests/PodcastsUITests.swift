import XCTest

/// tools/podcasts-sim.sh's second part (#5741), on the page as a person uses it: the home's Podcasts tile, an episode
/// played from its row, the bar at the foot and Now playing; then the device locked for a while and woken, the lock
/// screen with the episode and its buttons, whose pause and play are pressed. How far the sound went meanwhile is in
/// DebugPodcastsProbe's lines, which the script reads. Skipped unless the script sets PODCASTS_COMPUTER; pictures go to
/// PODCASTS_DIR.
@MainActor
final class PodcastsUITests: XCTestCase {
    let env = ProcessInfo.processInfo.environment

    override func setUp() { continueAfterFailure = false }

    func testAnEpisodePlaysWithTheScreenLocked() throws {
        guard let computer = env["PODCASTS_COMPUTER"], let hub = env["PODCASTS_HUB"] else { throw XCTSkip("run by tools/podcasts-sim.sh") }
        let app = XCUIApplication()
        app.launchArguments = ["-machine.url", computer, "-hub.url", hub, "-podcasts.saveEvery", "3", "-podprobe", "known:The long one",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let web = app.webViews.firstMatch
        let tile = web.buttons["Podcasts"]
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "no Podcasts tile on the home")
        for _ in 0..<3 where springboard.alerts.firstMatch.waitForExistence(timeout: 2) {
            springboard.alerts.firstMatch.buttons.element(boundBy: 1).tap()
        }
        for _ in 0..<6 where !tile.isHittable { app.swipeUp() }
        tile.tap()
        let play = web.buttons["Play The long one"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 15), "no episode to play")
        pause(1)
        shot("list")
        play.tap()
        let bar = web.buttons["Now playing: The long one"].firstMatch
        let plays = web.buttons["Pause The long one"].firstMatch.waitForExistence(timeout: 15)
        if !plays { shot("playing") }
        XCTAssertTrue(plays, "it doesn't play")
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "no bar at the foot")
        pause(1)
        shot("playing")
        bar.tap()
        let opened = web.sliders["Position"].waitForExistence(timeout: 5)
        if !opened { shot("now") }
        XCTAssertTrue(opened, "no Now playing")
        pause(1)
        shot("now")

        // Locked: XCUIDevice's own lock button, which only a test can press
        let button = NSSelectorFromString("pressLockButton")
        XCTAssertTrue(XCUIDevice.shared.responds(to: button))
        XCUIDevice.shared.perform(button)
        print("podcasts-ui: locked")
        pause(10)
        XCUIDevice.shared.perform(button)       // the lock screen lights up
        // By their identifiers: iOS's labels are in the simulator's language, and its icons may not be drawn there
        let center = springboard.buttons["UIA.MediaControls.NowPlaying.CenterButton"]
        XCTAssertTrue(center.waitForExistence(timeout: 8), "the lock screen has no player")
        XCTAssertTrue(springboard.buttons["UIA.MediaControls.NowPlaying.LeftButton"].exists, "no skip back")
        pause(1)
        shot("locked")
        let playing = center.label
        center.tap()
        pause(2)
        XCTAssertNotEqual(center.label, playing, "the lock screen's pause did nothing")
        print("podcasts-ui: paused on the lock screen")
        springboard.buttons["UIA.MediaControls.NowPlaying.RightButton"].tap()       // 30 s on, paused
        pause(2)
        center.tap()
        pause(3)
        XCTAssertEqual(center.label, playing, "the lock screen's play did nothing")
        print("podcasts-ui: plays again")
    }

    private func pause(_ seconds: TimeInterval) { RunLoop.current.run(until: .now.addingTimeInterval(seconds)) }

    private func shot(_ name: String) {
        guard let dir = env["PODCASTS_DIR"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appending(path: "podcasts-\(name).png"))
    }
}
