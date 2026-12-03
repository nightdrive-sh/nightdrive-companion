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
