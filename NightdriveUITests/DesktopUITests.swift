import XCTest

/// tools/desktop-sim.sh's Desktop end to end (Nightdrive #4363): the page's Desktop card opens the app's view, the test
/// computer (tools/desktop-computer.py) hands out a test wayvnc's screen, a tap on the right half clicks there (the
/// sandbox has a terminal on each half, the left one focused), and the on-screen keyboard types a line into it, which
/// writes the terminal's name to a file there: what the click and the keys did is checked on the sandbox's side.
/// Skipped unless the script sets DESKTOP_COMPUTER.
@MainActor
final class DesktopUITests: XCTestCase {
    let env = ProcessInfo.processInfo.environment

    override func setUp() { continueAfterFailure = false }

    func testTheScreenShowsATapClicksAndTypingTypes() throws {
        guard let computer = env["DESKTOP_COMPUTER"] else { throw XCTSkip("run by tools/desktop-sim.sh") }
        let app = XCUIApplication()
        app.launchArguments = ["-machine.url", computer]
        app.launch()

        // The page's home: its Desktop card, there only in an app with bridge 5
        let card = app.webViews.buttons["Desktop"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30), "no Desktop card on the page")
        shot("home")
        card.tap()

        let connected = app.descendants(matching: .any)["desktop.connected"]
        if !connected.waitForExistence(timeout: 30) {
            let failed = app.staticTexts["desktop.failed"]
            XCTFail("not connected: \(failed.exists ? failed.label : "no answer")")
        }
        RunLoop.current.run(until: .now.addingTimeInterval(2))     // the first full picture
        shot("screen")

        // The right terminal's middle: the computer's focus moves there
        let screen = app.descendants(matching: .any)["desktop.screen"]
        XCTAssertTrue(screen.exists)
        screen.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)).tap()
        RunLoop.current.run(until: .now.addingTimeInterval(1))

        app.buttons["desktop.keyboard"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no on-screen keyboard")
        // The keys tapped one by one: typeText wants a text field's focus, which a UIKeyInput of its own doesn't report
        let keyboard = app.keyboards.firstMatch
        for c in "touch ipadtyped" { tapKey(keyboard, c == " " ? [" ", "space", "välilyönti"] : [String(c)]) }
        tapKey(keyboard, ["Return", "return", "rivinvaihto", "Rivinvaihto", "Enter", "enter"])
        RunLoop.current.run(until: .now.addingTimeInterval(1.5))
        shot("typed")

        app.buttons["desktop.close"].tap()
        RunLoop.current.run(until: .now.addingTimeInterval(1.5))
    }

    /// Mirror | Extend (Nightdrive #4396): Extend asks the computer for a screen of the view's size in pixels at the
    /// device's scale, the pick is there again after a relaunch and its first start extends, and a Nightdrive before
    /// #4364 (it mirrors whatever was asked) gets "Update Nightdrive" and its share stopped. With a real wayvnc behind
    /// the test computer (DESKTOP_VNC set) the extended screen connects too.
    func testExtendAsksForThisScreenAndIsKept() throws {
        guard let computer = env["DESKTOP_COMPUTER"] else { throw XCTSkip("run by tools/desktop-sim.sh") }
        let app = XCUIApplication()
        app.launchArguments = ["-machine.url", computer, "-desktop", "YES"]
        mock(computer, "old", ["old": false])
        app.launch()
        let mode = app.segmentedControls["desktop.mode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 30), "no Mirror | Extend")
        mode.buttons["Mirror"].tap()
        XCTAssertNotNil(start(computer, timeout: 10) { $0["mode"] == nil }, "no mirror's start")
        mock(computer, "reset")

        mode.buttons["Extend"].tap()
        let extend = try XCTUnwrap(start(computer, timeout: 10) { $0["mode"] as? String == "extend" }, "no extend")
        let w = try XCTUnwrap(extend["width"] as? Int), h = try XCTUnwrap(extend["height"] as? Int)
        let scale = try XCTUnwrap(extend["scale"] as? Int)
        let screen = app.windows.firstMatch.frame.size
        XCTAssertEqual(CGFloat(scale), UIScreen.main.scale)
        // The view below the bar, to the screen's edges: the window's width, its height below the bar (44 points high)
        let below = screen.height - (mode.frame.midY + 22)
        XCTAssertEqual(CGFloat(w), screen.width * CGFloat(scale), accuracy: CGFloat(2 * scale))
        XCTAssertEqual(CGFloat(h), below * CGFloat(scale), accuracy: CGFloat(2 * scale), "for a \(screen) screen")
        XCTAssertNil(extend["output"])
        XCTAssertTrue(mode.buttons["Extend"].isSelected)
        if env["DESKTOP_VNC_REAL", default: ""] != "" {
            XCTAssertTrue(app.descendants(matching: .any)["desktop.connected"].waitForExistence(timeout: 30),
                          "the extended screen didn't connect")
            RunLoop.current.run(until: .now.addingTimeInterval(2))
        }
        shot("extend")

        // Kept: the next time starts extended without a tap
        app.terminate()
        mock(computer, "reset")
        app.launch()
        XCTAssertTrue(mode.waitForExistence(timeout: 30))
        XCTAssertTrue(mode.buttons["Extend"].isSelected, "the pick wasn't kept")
        XCTAssertNotNil(start(computer, timeout: 10) { $0["mode"] as? String == "extend" }, "the first start didn't extend")

        // An old Nightdrive mirrors instead: the app says to update it and stops that share
        app.terminate()
        mock(computer, "old", ["old": true])
        mock(computer, "reset")
        app.launch()
        let failed = app.staticTexts["desktop.failed"]
        XCTAssertTrue(failed.waitForExistence(timeout: 30), "no word for an old Nightdrive")
        XCTAssertTrue(failed.label.contains("Update Nightdrive"), failed.label)
        XCTAssertTrue(calls(computer).contains { $0.path == "/api/vnc/stop" }, "the mirror it made wasn't stopped")
        shot("old")
        mock(computer, "old", ["old": false])

        // Back to Mirror, as the other test expects it
        mock(computer, "reset")
        mode.buttons["Mirror"].tap()
        XCTAssertNotNil(start(computer, timeout: 10) { $0["mode"] == nil })
        app.terminate()
    }

    /// The test computer's record of the app's starts and stops
    func calls(_ computer: String) -> [(path: String, body: [String: Any])] {
        guard let url = URL(string: "mock/calls", relativeTo: URL(string: computer)),
              let data = try? Data(contentsOf: url),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let calls = o["calls"] as? [[String: Any]] else { return [] }
        return calls.map { ($0["path"] as? String ?? "", $0["body"] as? [String: Any] ?? [:]) }
    }

    /// The first start's body that `matches`, waited for
    func start(_ computer: String, timeout: TimeInterval, matches: ([String: Any]) -> Bool) -> [String: Any]? {
        let end = Date.now.addingTimeInterval(timeout)
        repeat {
            if let c = calls(computer).first(where: { $0.path == "/api/vnc/start" && matches($0.body) }) { return c.body }
            RunLoop.current.run(until: .now.addingTimeInterval(0.3))
        } while Date.now < end
        return nil
    }

    func mock(_ computer: String, _ what: String, _ body: [String: Any] = [:]) {
        var req = URLRequest(url: URL(string: "mock/\(what)", relativeTo: URL(string: computer))!)
        req.httpMethod = "POST"
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let done = expectation(description: what)
        URLSession.shared.dataTask(with: req) { _, _, _ in done.fulfill() }.resume()
        wait(for: [done], timeout: 5)
    }

    /// One of the on-screen keyboard's keys, by any of its labels (the simulator's language names them); a symbol on
    /// the other page of keys after switching to it
    func tapKey(_ keyboard: XCUIElement, _ labels: [String]) {
        for label in labels {
            for key in [keyboard.keys[label], keyboard.buttons[label]] where key.exists && key.isHittable {
                key.tap()
                return
            }
        }
        let more = keyboard.keys.matching(NSPredicate(format: "label BEGINSWITH '.?123' OR label BEGINSWITH 'numbers' OR label BEGINSWITH 'more'")).firstMatch
        if more.exists {
            more.tap()
            for label in labels where keyboard.keys[label].exists {
                keyboard.keys[label].tap()
                let back = keyboard.keys.matching(NSPredicate(format: "label BEGINSWITH 'ABC' OR label BEGINSWITH 'letters'")).firstMatch
                if back.exists { back.tap() }
                return
            }
        }
        XCTFail("no key \(labels) among \(keyboard.keys.allElementsBoundByIndex.map(\.label)) \(keyboard.buttons.allElementsBoundByIndex.map(\.label))")
    }

    /// simctl's picture of the whole screen, by the script: `<name>.want`, then `<name>.png`
    func shot(_ name: String) {
        guard let dir = env["DESKTOP_SHOTS"] else { return }
        let folder = URL(fileURLWithPath: dir)
        let png = folder.appending(path: "\(name).png")
        try? FileManager.default.removeItem(at: png)
        FileManager.default.createFile(atPath: folder.appending(path: "\(name).want").path, contents: nil)
        let end = Date.now.addingTimeInterval(15)
        while !FileManager.default.fileExists(atPath: png.path), Date.now < end {
            RunLoop.current.run(until: .now.addingTimeInterval(0.3))
        }
    }
}
