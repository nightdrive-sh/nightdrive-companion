import XCTest

/// tools/shots-sim.sh's pictures for a release and the docs (Nightdrive #3054): the app on Companion's demo, on its side
/// on an iPad (its usual way), upright on a phone: the home with its tiles, the Sessions view with a tile for each session, then a session's own
/// view, each opened by a real tap as a user's. Skipped unless the script sets SHOTS_COMPUTER.
///
/// A screenshot is asked of the script by writing `<name>.want` in SHOTS_DIR and waiting for `<name>.png`: simctl's
/// picture has the whole screen, with the status bar the script set.
@MainActor
final class ShotsUITests: XCTestCase {
    let env = ProcessInfo.processInfo.environment

    override func setUp() { continueAfterFailure = false }

    func testTheHomeAndASessionsView() throws {
        guard let computer = env["SHOTS_COMPUTER"] else { throw XCTSkip("run by tools/shots-sim.sh") }
        // An iPad on its side, as it's usually held; a phone upright (Nightdrive #5613)
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        // In English whatever the simulator speaks: the page's dates (a task's "Fri") follow the app's language
        app.launchArguments = ["-machine.url", computer, "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        // iOS's questions (speech recognition, the microphone) over the page: the second button allows, in whatever
        // language the simulator speaks
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<3 {
            let alert = springboard.alerts.firstMatch
            guard alert.waitForExistence(timeout: 6) else { break }
            alert.buttons.element(boundBy: 1).tap()
        }

        // The home's Sessions card says the page is there (its name may be one element with its line, or the card's)
        let sessions = app.webViews.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Sessions'")).firstMatch
        let found = sessions.waitForExistence(timeout: 25)
        if !found { shot("start"); print("shots-ui: tree\n\(app.debugDescription.prefix(4000))") }
        XCTAssertTrue(found, "no Sessions card on the home")
        RunLoop.current.run(until: .now.addingTimeInterval(5))     // the other tiles fill in: Today, Deck's cover
        shot("home")

        sessions.tap()
        let show = app.webViews.buttons.matching(identifier: "Show")
        XCTAssertTrue(show.firstMatch.waitForExistence(timeout: 10), "no session tiles")
        RunLoop.current.run(until: .now.addingTimeInterval(3))
        shot("sessions")

        // The session named in SHOTS_SESSION (its topic, as on its tile), else the first
        let topic = env["SHOTS_SESSION"] ?? ""
        var target = show.firstMatch
        if !topic.isEmpty {
            for i in 0..<show.count {
                let b = show.element(boundBy: i)
                let tile = app.webViews.otherElements.containing(.staticText, identifier: topic)
                    .containing(.button, identifier: "Show").element(boundBy: 0)
                if tile.exists, tile.frame.contains(CGPoint(x: b.frame.midX, y: b.frame.midY)) { target = b; break }
            }
        }
        target.tap()
        RunLoop.current.run(until: .now.addingTimeInterval(3))     // the view slides in, its log loads
        shot("session")
    }

    func shot(_ name: String) {
        guard let dir = env["SHOTS_DIR"] else { return }
        let folder = URL(fileURLWithPath: dir)
        let png = folder.appending(path: "\(name).png")
        try? FileManager.default.removeItem(at: png)
        FileManager.default.createFile(atPath: folder.appending(path: "\(name).want").path, contents: nil)
        let end = Date.now.addingTimeInterval(20)
        while !FileManager.default.fileExists(atPath: png.path), Date.now < end {
            RunLoop.current.run(until: .now.addingTimeInterval(0.3))
        }
        print("shots-ui: \(name)")
    }
}
