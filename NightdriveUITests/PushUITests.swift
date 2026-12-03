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
final class PushUITests: XCTestCase {
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let env = ProcessInfo.processInfo.environment
    let title = "Release notes: which picture?"
    let body = "The dark one or the light one, for the top of the page"

    override func setUp() { continueAfterFailure = false }

    func testANotificationShowsAndItsTapOpensTheTask() throws {
        guard let computer = env["PUSH_COMPUTER"], let hub = env["PUSH_HUB"], let relay = env["PUSH_RELAY"] else {
            throw XCTSkip("run by tools/push-sim.sh")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-machine.url", computer, "-hub.url", hub, "-tasksprobe", "YES",
                               "-push.on", "YES", "-push.relay", relay, "-push.fakeToken", "YES"]
        app.launch()
        // iOS's question; the second button allows, in whatever language the simulator speaks
        let alert = springboard.alerts.firstMatch
        if alert.waitForExistence(timeout: 10) { alert.buttons.element(boundBy: 1).tap() }
        waitForSubscription(computer)

        XCUIDevice.shared.press(.home)
        // Truly in the background first
        XCTAssertTrue(springboard.wait(for: .runningForeground, timeout: 5))
        RunLoop.current.run(until: .now.addingTimeInterval(1.5))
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

    /// The app registers at the relay and subscribes on the computer in the background
    func waitForSubscription(_ computer: String) {
        let deadline = Date.now.addingTimeInterval(30)
        while Date.now < deadline {
            if let subs = call(computer, "GET", "mock/subs")?["subs"] as? [Any], !subs.isEmpty { return }
            RunLoop.current.run(until: .now.addingTimeInterval(0.5))
        }
        XCTFail("the app never subscribed on the computer")
    }

    func shot(_ name: String) {
        guard let dir = env["PUSH_SHOTS"] else { return }
        let folder = URL(fileURLWithPath: dir)
        let png = folder.appending(path: "\(name).png")
        try? FileManager.default.removeItem(at: png)
        FileManager.default.createFile(atPath: folder.appending(path: "\(name).want").path, contents: nil)
        let end = Date.now.addingTimeInterval(15)
        while !FileManager.default.fileExists(atPath: png.path), Date.now < end {
            RunLoop.current.run(until: .now.addingTimeInterval(0.3))
        }
    }

    /// The test computer's side door (tools/push-computer.py): its JSON answer
    @discardableResult
    func call(_ base: String, _ method: String, _ path: String, _ body: [String: Any]? = nil) -> [String: Any]? {
        var req = URLRequest(url: URL(string: base)!.appending(path: path))
        req.httpMethod = method
        req.setValue("127.0.0.1:\(URL(string: base)!.port ?? 80)", forHTTPHeaderField: "Host")
        if let body { req.httpBody = try? JSONSerialization.data(withJSONObject: body) }
        let done = expectation(description: path)
        nonisolated(unsafe) var out: [String: Any]?
        URLSession.shared.dataTask(with: req) { data, _, _ in
            out = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 10)
        return out
    }
}
