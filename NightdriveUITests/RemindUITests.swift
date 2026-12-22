import XCTest

/// tools/remind-sim.sh's reminder buttons (Nightdrive #4498): the app subscribes on a test computer through a local
/// relay as in PushUITests, then with the app in the background the computer sends two reminders. Each banner is held
/// open to show its buttons (Done, Later: 15 min, Later: 1 h, Tomorrow 9:00), and one is pressed: Done on the first,
/// Tomorrow 9:00 on the second. The app must stay in the background; the script checks that the computer ran
/// `remind done r1` and `remind later r2 tomorrow`. Two more come with the computer's name on the Hub, and the computer
/// doesn't answer their presses (ids off-…): the script finds those on its test Hub (#5734). Skipped unless the script
/// sets PUSH_COMPUTER.
@MainActor
final class RemindUITests: XCTestCase, PushUITesting {
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let env = ProcessInfo.processInfo.environment

    override func setUp() { continueAfterFailure = false }

    func testAReminderIsAnsweredFromItsNotification() throws {
        guard let computer = env["PUSH_COMPUTER"], let relay = env["PUSH_RELAY"] else {
            throw XCTSkip("run by tools/remind-sim.sh")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-machine.url", computer, "-push.on", "YES", "-push.relay", relay, "-push.fakeToken", "YES"]
        if let hub = env["PUSH_HUB"] { app.launchArguments += ["-hub.url", hub] }
        app.launch()
        // iOS's questions, notifications' and then speech recognition's: the second button allows, in any language.
        // One left open keeps the app in front, and the presses' check below would mean nothing.
        let alert = springboard.alerts.firstMatch
        var asked = 0
        while asked < 3, alert.waitForExistence(timeout: asked == 0 ? 10 : 3) {
            alert.buttons.element(boundBy: 1).tap()
            asked += 1
            RunLoop.current.run(until: .now.addingTimeInterval(0.5))
        }
        waitForSubscription(computer)

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(springboard.wait(for: .runningForeground, timeout: 5))
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended,
                      "the app didn't go to the background")
        RunLoop.current.run(until: .now.addingTimeInterval(1.5))

        answer(computer, id: "r1", text: "Bins out", press: "Done", shots: true)
        answer(computer, id: "r2", text: "Call the plumber", press: "Tomorrow 9:00", shots: false)
        if env["PUSH_HUB"] != nil {
            answer(computer, id: "off-1", text: "Water the plants", press: "Done", shots: false, host: "laptop-0a1b2c3d")
            answer(computer, id: "off-2", text: "Feed the cat", press: "Later: 15 min", shots: false, host: "laptop-0a1b2c3d")
            XCTAssertFalse(springboard.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS 'Reminder not changed'")).firstMatch.exists)
        }
        XCTAssertNotEqual(app.state, .runningForeground, "a press opened the app")
    }

    /// A reminder sent, its banner held open, `press` pressed; the app given time to answer the computer
    func answer(_ computer: String, id: String, text: String, press: String, shots: Bool, host: String? = nil) {
        var message = ["title": "Reminder", "body": text, "app": "remind", "remind": id]
        message["host"] = host
        call(computer, "POST", "mock/remind", message)
        let banner = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text))
            .firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 20), "no banner for \(id)")
        if shots { shot("banner") }
        banner.press(forDuration: 1.5)
        let button = springboard.buttons[press]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "no \(press) on \(id)'s notification")
        for other in ["Done", "Later: 15 min", "Later: 1 h", "Tomorrow 9:00"] {
            XCTAssertTrue(springboard.buttons[other].exists, "no \(other) on \(id)'s notification")
        }
        if shots { shot("buttons") }
        print("push-ui: \(id) pressing \(press)")
        button.tap()
        RunLoop.current.run(until: .now.addingTimeInterval(4))
        if shots { shot("pressed") }
    }
}
