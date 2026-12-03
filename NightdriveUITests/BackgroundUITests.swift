import XCTest

/// tools/refresh-sim.sh's long time away (Nightdrive #4382): the app goes to the background, iOS runs the Hub's
/// background refresh there (BGAppRefreshTask, through DebugRefreshProbe), the script ends the page's web content
/// process as iOS does after a while away, and the app comes back to the front: it must still be the same process (no
/// crash), and the page and the Hub sync come back (the script checks those in the log). Build 126 trapped here: the
/// refresh's handler was the main actor's and iOS called it on a queue of its own. Skipped unless the script sets
/// REFRESH_COMPUTER and REFRESH_HUB.
///
/// The script is asked to act by writing `<step>.want` in REFRESH_STEPS and waiting for `<step>.done`.
@MainActor
final class BackgroundUITests: XCTestCase {
    let env = ProcessInfo.processInfo.environment

    override func setUp() { continueAfterFailure = false }

    func testTheAppSurvivesABackgroundRefreshAndComesBack() throws {
        guard let computer = env["REFRESH_COMPUTER"], let hub = env["REFRESH_HUB"] else {
            throw XCTSkip("run by tools/refresh-sim.sh")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-machine.url", computer, "-hub.url", hub, "-hubprobe", "YES", "-webprobe", "YES",
                               "-refreshprobe", "YES"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        RunLoop.current.run(until: .now.addingTimeInterval(12))   // the page loads and reports, the live sync runs
        step("front")

        // Another app to the front sends this one to the background (the home button's press didn't, on iOS 27)
        let other = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        other.activate()
        XCTAssertTrue(other.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended,
                      "the app didn't go to the background: \(app.state.rawValue)")
        print("refresh-ui: in the background (state \(app.state.rawValue))")
        // The refresh runs as the app goes (DebugRefreshProbe) and syncs with the Hub; a trap ends the process
        RunLoop.current.run(until: .now.addingTimeInterval(8))
        XCTAssertNotEqual(app.state, .notRunning, "the app ended in the background: the refresh's handler crashed")
        print("refresh-ui: still running after the refresh (state \(app.state.rawValue))")
        step("away")     // the script ends the web content process and puts a task on the Hub

        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        RunLoop.current.run(until: .now.addingTimeInterval(14))   // the page loads again and reports
        XCTAssertEqual(app.state, .runningForeground, "the app didn't stay in the front")
        step("back")
    }

    func step(_ name: String) {
        guard let dir = env["REFRESH_STEPS"] else { return }
        let folder = URL(fileURLWithPath: dir)
        let done = folder.appending(path: "\(name).done")
        try? FileManager.default.removeItem(at: done)
        FileManager.default.createFile(atPath: folder.appending(path: "\(name).want").path, contents: nil)
        let end = Date.now.addingTimeInterval(30)
        while !FileManager.default.fileExists(atPath: done.path), Date.now < end {
            RunLoop.current.run(until: .now.addingTimeInterval(0.3))
        }
        print("refresh-ui: \(name)")
    }
}
