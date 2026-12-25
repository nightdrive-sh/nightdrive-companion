import XCTest

/// tools/top-sim.sh's done-when of Nightdrive #5971: a tap on the status bar scrolls what is in view to its start. The
/// page's side is DebugTopProbe's: it opens each scene, scrolls it down and says it is ready and where to tap, then where
/// its boxes are. The home, a list, a sheet over it (which stays open, its draft and selection too, the list behind it
/// where it was), and on an iPad a list and a page side by side, each by the tap over it.
/// Skipped unless the script sets TOP_COMPUTER. Pictures by simctl: `<name>.want` in TOP_DIR.
@MainActor
final class TopTapUITests: XCTestCase {
    let env = ProcessInfo.processInfo.environment

    override func setUp() { continueAfterFailure = true }

    func testATapOnTheStatusBar() throws {
        guard let computer = env["TOP_COMPUTER"] else { throw XCTSkip("run by tools/top-sim.sh") }
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = pad ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-machine.url", computer, "-topprobe", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<3 {
            let alert = springboard.alerts.firstMatch
            guard alert.waitForExistence(timeout: 5) else { break }
            alert.buttons.element(boundBy: 1).tap()
        }
        var expected = ["home": "boxes=0 ", "list": "boxes=0 ", "sheet": "boxes=0,350 "]
        if pad { expected["left"] = "boxes=0,350 "; expected["right"] = "boxes=350,0 " }
        for name in ["home", "list", "sheet"] + (pad ? ["left", "right"] : []) {
            guard let ready = said(app, "top ready \(name) ", 30) else { return XCTFail("\(name) never came") }
            shot("\(name)-before")
            let x = Double(ready.split(separator: " ").last ?? "60") ?? 60
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: 12)).tap()
            guard let done = said(app, "top done \(name) ", 25) else { XCTFail("\(name): nothing after the tap"); continue }
            print("top-ui: \(done)")
            XCTAssertTrue(done.contains(expected[name]!), done)
            XCTAssertTrue(done.contains("presses=0 "), done)
            if name == "sheet" { XCTAssertTrue(done.contains("sheet=open draft=15:2-7"), done) }
            shot("\(name)-after")
        }
    }

    /// The probe's label once it starts so
    func said(_ app: XCUIApplication, _ start: String, _ seconds: Double) -> String? {
        let text = app.webViews.firstMatch.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
        return text.waitForExistence(timeout: seconds) ? text.label : nil
    }

    func shot(_ name: String) {
        guard let dir = env["TOP_DIR"] else { return }
        let png = URL(fileURLWithPath: dir).appending(path: "\(name).png")
        FileManager.default.createFile(atPath: dir + "/\(name).want", contents: nil)
        let end = Date.now.addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: png.path), Date.now < end {
            RunLoop.current.run(until: .now.addingTimeInterval(0.1))
        }
    }
}
