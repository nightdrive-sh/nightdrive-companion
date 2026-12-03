import XCTest

/// tools/start-sim.sh's cold start (Nightdrive #4392), once for each state the script puts the computer in (on, off,
/// out of reach): from the launch on, every look at the screen has something on it, the start's cover (the launch
/// screen's mark) or the page's home, never one flat colour; the home's frame is drawn within START_LOAD_MS of the web
/// view's load (DebugStartProbe's line, read through accessibility), not after the computer's 6 s timeout as before,
/// and the cover is gone. Under XCUITest everything is ~3x slower than a plain launch (its accessibility), so the
/// start's own timing is tools/start-sim.sh's (FRAME_MS, from the process's start). Skipped unless the script sets
/// START_COMPUTER.
@MainActor
final class StartUITests: XCTestCase {
    let env = ProcessInfo.processInfo.environment

    override func setUp() { continueAfterFailure = false }

    func testAColdStartShowsTheHomeAtOnceWithNoBlankFrame() throws {
        guard let computer = env["START_COMPUTER"] else { throw XCTSkip("run by tools/start-sim.sh") }
        let limit = Int(env["START_LOAD_MS"] ?? "") ?? 3000
        let app = XCUIApplication()
        app.launchArguments = ["-machine.url", computer, "-startprobe", "YES"]
        app.terminate()
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))

        // Looks at the screen for 3 s: each one the cover's mark or the page, not a blank screen
        let cover = app.otherElements["start-cover"]
        var looks = 0, covered = 0
        let end = Date.now.addingTimeInterval(3)
        while Date.now < end {
            let shot = XCUIScreen.main.screenshot()
            let spread = Self.spread(shot.image)
            looks += 1
            if cover.exists { covered += 1 }
            XCTAssertGreaterThan(spread, 1.0, "a blank frame at look \(looks) (spread \(spread))")
            if spread <= 1.0 { add(XCTAttachment(screenshot: shot)) }
        }
        print("start-ui: \(looks) looks, the cover in \(covered)")

        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 2), "no page")
        XCTAssertFalse(cover.exists, "the start's cover is still over the page")
        let probe = app.descendants(matching: .any)["start-probe"]
        XCTAssertTrue(probe.waitForExistence(timeout: 2))
        let line = probe.label
        print("start-ui: probe \(line)")
        let times = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] ?? [:]
        let load = times["load"] as? Int ?? 0
        let frame = (times["frame"] as? Int ?? .max) - load, shown = (times["shown"] as? Int ?? .max) - load
        XCTAssertLessThanOrEqual(frame, limit, "the home's frame came \(frame) ms after the web view's load")
        XCTAssertLessThanOrEqual(shown, limit + 200, "the cover went \(shown) ms after the web view's load")
        XCTAssertGreaterThan(times["tiles"] as? Int ?? 0, 0, "no tiles on the home")
    }

    /// How much the screen's middle varies, as the standard deviation of its grey (0–255) on a small copy: about 0 for
    /// one flat colour. The status bar and the home indicator are left out, as they are there on a blank screen too.
    static func spread(_ image: UIImage) -> Double {
        guard let cg = image.cgImage else { return 0 }
        let w = 60, h = 130
        var pixels = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return 0 }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let rows = pixels[(w * h / 12)..<(w * h * 11 / 12)].map(Double.init)
        let mean = rows.reduce(0, +) / Double(rows.count)
        return (rows.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(rows.count)).squareRoot()
    }
}
