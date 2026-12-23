import XCTest

/// tools/push-sim.sh's notification end to end (Nightdrive #4360): the app turns notifications on (iOS's question
/// answered here), registers at a local relay and subscribes on a test computer (tools/push-computer.py); with the app
/// in the background the computer sends a Tasks question encrypted as Nightdrive #2894's contract says, the relay hands
/// it to the simulator with simctl, the banner shows, and a tap opens its task in the page (the script checks that in
/// the page's probe). Skipped unless the script sets PUSH_COMPUTER.
///
/// A screenshot is asked of the script by writing `<name>.want` in PUSH_SHOTS and waiting for `<name>.png`: simctl's
/// picture has the whole screen, the banner included.
@MainActor
final class PushUITests: XCTestCase, PushUITesting {
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let env = ProcessInfo.processInfo.environment
    let title = "Release notes: which picture?"
    let body = "The dark one or the light one, for the top of the page"

    override func setUp() { continueAfterFailure = false }

    func testANotificationShowsAndItsTapOpensTheTask() throws {
        guard let computer = env["PUSH_COMPUTER"], let hub = env["PUSH_HUB"], let relay = env["PUSH_RELAY"] else {
            throw XCTSkip("run by tools/push-sim.sh")
        }
        let app = launched(computer, hub, relay)
        call(computer, "POST", "mock/send", ["title": title, "body": body, "app": "tasks", "task": 40])

        // The extension's title, or the relay's fallback where the simulator doesn't run the extension
        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS 'A notification from your computer'", title))
            .firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 20), "no banner")
        shot("banner")
        let label = banner.label
        print("push-ui: banner \(label)")

        // Tapped either way: the app opens the payload itself when the extension didn't
        banner.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        RunLoop.current.run(until: .now.addingTimeInterval(8))   // the page loads, then opens the task
        shot("opened")
        // The simulator doesn't run notification service extensions for a simctl push (checked on iOS 27, as Ferry found
        // on 26): there the relay's fallback is all it can show. PUSH_EXPECT_TITLE=1 where the extension runs.
        if label.contains(title) || env["PUSH_EXPECT_TITLE"] == "1" {
            XCTAssertTrue(label.contains(title), "the banner has the relay's fallback, not the title: \(label)")
            XCTAssertTrue(label.contains(body), "the banner has no body: \(label)")
        } else {
            print("push-ui: the relay's fallback: the extension didn't run (the simulator's simctl push)")
        }
    }

    /// A push may carry a `notice` of its own in the clear, which on a phone the extension writes: a tap and a button go
    /// by the encrypted payload all the same (#5772). The script checks that #41's page opened last, not the forged
    /// #40's, and that the computer got `r1` done and never `forged`.
    func testForgedNoticeChangesNeitherTheTapNorTheButton() throws {
        guard let computer = env["PUSH_COMPUTER"], let hub = env["PUSH_HUB"], let relay = env["PUSH_RELAY"] else {
            throw XCTSkip("run by tools/push-sim.sh")
        }
        let app = launched(computer, hub, relay)
        answer(computer, id: "r1", text: "Bins out", press: "Done", shots: false, forged: ["remind": "forged"])
        XCTAssertNotEqual(app.state, .runningForeground, "the press opened the app")

        call(computer, "POST", "mock/hand", ["title": "Which plants?", "body": "The balcony's too", "app": "tasks",
                                             "task": 41, "forged": ["task": 40]])
        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Which plants?'")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 20), "no banner")
        banner.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        RunLoop.current.run(until: .now.addingTimeInterval(8))
        shot("forged")
    }

    /// The app started, subscribed on the computer and left in the background
    func launched(_ computer: String, _ hub: String, _ relay: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-machine.url", computer, "-hub.url", hub, "-tasksprobe", "YES",
                               "-push.on", "YES", "-push.relay", relay, "-push.fakeToken", "YES"]
        app.launch()
        allowAndWaitForSubscription(computer)
        XCUIDevice.shared.press(.home)
        // Truly in the background first
        XCTAssertTrue(springboard.wait(for: .runningForeground, timeout: 5))
        RunLoop.current.run(until: .now.addingTimeInterval(1.5))
        return app
    }
}
