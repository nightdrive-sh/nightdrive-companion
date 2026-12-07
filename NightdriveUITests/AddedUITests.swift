import XCTest

/// tools/added-sim.sh's done-when of Nightdrive #4484: the tasks a run added are one card in its thread on the page, as
/// in Tasks on the desktop (Nightdrive's config/companion/web/addedcard.js). On Companion's demo, whose task #4101's
/// thread has two such cards (taskruns.DEMO_THREADS: #4112 and #4113 in a row, then #4109 alone), the task's page is
/// opened from the home's Tasks tile, and the cards' buttons are pressed: Do task on #4109 (its run starts: the demo
/// gives it a session, so the button goes), then the card of two opened and its Undo (both struck through, Undo gone).
/// Skipped unless the script sets ADDED_COMPUTER. Pictures as ShotsUITests asks for them: `<name>.want` in ADDED_DIR.
@MainActor
final class AddedUITests: XCTestCase {
    let env = ProcessInfo.processInfo.environment

    override func setUp() { continueAfterFailure = false }

    func testTheAddedCardsAndTheirButtons() throws {
        guard let computer = env["ADDED_COMPUTER"] else { throw XCTSkip("run by tools/added-sim.sh") }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["-machine.url", computer, "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<3 {
            let alert = springboard.alerts.firstMatch
            guard alert.waitForExistence(timeout: 6) else { break }
            alert.buttons.element(boundBy: 1).tap()
        }
        let web = app.webViews.firstMatch
        let any = web.descendants(matching: .any)
        func labeled(_ text: String) -> XCUIElement {
            any.matching(NSPredicate(format: "label == %@", text)).firstMatch
        }

        // #4101 is in Needs you (a reply not read): its row on the home's Tasks tile opens its page. The tile is one
        // button to VoiceOver (its rows inside aren't elements of their own), so the row is tapped where it is: the
        // demo's Needs you has six rows, #4101 the fifth (its title at 0.62 of the tile's height on an iPad on its side)
        let tile = web.buttons["Tasks"]
        let found = tile.waitForExistence(timeout: 25)
        if !found { shot("start"); tree(app) }
        XCTAssertTrue(found, "no Tasks tile on the home")
        RunLoop.current.run(until: .now.addingTimeInterval(3))     // its rows fill in
        tile.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.62)).tap()
        // Narrow, the page has a Note | Claude switch; wide, the conversation is a column of its own
        let claude = web.buttons["Claude"]
        if claude.waitForExistence(timeout: 4) { claude.tap() }
        let card = any.matching(NSPredicate(format: "label CONTAINS '2 tasks added'")).firstMatch
        let shown = card.waitForExistence(timeout: 15)
        if !shown { shot("page"); tree(app) }
        XCTAssertTrue(shown, "no card of the two tasks added")
        RunLoop.current.run(until: .now.addingTimeInterval(2))
        shot("cards")

        // Do task on #4109's card: its run starts, so the card has no Do task any more
        let start = labeled("Start its run")
        XCTAssertTrue(start.waitForExistence(timeout: 5), "no Do task on #4109's card")
        start.tap()
        XCTAssertTrue(wait(until: { !start.exists }, 10), "Do task still there after it started")
        print("added-ui: do task started #4109's run")

        // The card of two opened: its rows, each with its own Do task; then its Undo takes both back
        card.tap()
        let opened = labeled("Idea: Tasks on the watch").waitForExistence(timeout: 5)
        if !opened { shot("unopened"); tree(app) }
        XCTAssertTrue(opened, "the card didn't open")
        RunLoop.current.run(until: .now.addingTimeInterval(1))
        shot("opened")
        let undo = labeled("Take back the 2 tasks still here")
        XCTAssertTrue(undo.waitForExistence(timeout: 5), "no Undo on the card of two")
        undo.tap()
        XCTAssertTrue(wait(until: { !undo.exists }, 10), "Undo still there after both were taken back")
        print("added-ui: undo took both back")
        RunLoop.current.run(until: .now.addingTimeInterval(1))
        shot("undone")
    }

    /// The accessibility tree into ADDED_DIR/tree.txt, for a test that didn't find what it looked for
    func tree(_ app: XCUIApplication) {
        guard let dir = env["ADDED_DIR"] else { return }
        try? app.debugDescription.write(toFile: dir + "/tree.txt", atomically: true, encoding: .utf8)
    }

    func wait(until ok: () -> Bool, _ seconds: Double) -> Bool {
        let end = Date.now.addingTimeInterval(seconds)
        while !ok(), Date.now < end { RunLoop.current.run(until: .now.addingTimeInterval(0.3)) }
        return ok()
    }

    func shot(_ name: String) {
        guard let dir = env["ADDED_DIR"] else { return }
        let folder = URL(fileURLWithPath: dir)
        let png = folder.appending(path: "\(name).png")
        try? FileManager.default.removeItem(at: png)
        FileManager.default.createFile(atPath: folder.appending(path: "\(name).want").path, contents: nil)
        let end = Date.now.addingTimeInterval(20)
        while !FileManager.default.fileExists(atPath: png.path), Date.now < end {
            RunLoop.current.run(until: .now.addingTimeInterval(0.3))
        }
        print("added-ui: \(name)")
    }
}
