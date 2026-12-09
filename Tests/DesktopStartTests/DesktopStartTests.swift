import Foundation
import XCTest

@testable import DesktopStart

/// The Desktop view's Mirror | Extend (Nightdrive #4396, #4364's contract): what POST /api/vnc/start carries in each
/// mode, the pick kept for the next time, and an old Nightdrive's mirror told from an extend.
final class DesktopStartTests: XCTestCase {
    func body(_ start: DesktopStart) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: start.json()) as? [String: Any])
    }

    func testMirrorsBodyIsAsBeforeModes() throws {
        XCTAssertEqual(try DesktopStart.mirror().json(), Data("{}".utf8))
        let one = try body(.mirror(output: "DP-2"))
        XCTAssertEqual(one as NSDictionary, ["output": "DP-2"])
        XCTAssertNil(one["mode"], "a Nightdrive before #4364 must read mirror's start as it did")
    }

    func testExtendSendsThePixelsAndTheScale() throws {
        // An iPad Pro 13-inch's screen below the bar: 1032 × 1332 points at 2×
        let b = try body(.extend(points: CGSize(width: 1032, height: 1332), scale: 2))
        XCTAssertEqual(b as NSDictionary, ["mode": "extend", "width": 2064, "height": 2664, "scale": 2])
        // An iPhone at 3×, its points not whole nor even: down to even whole points, so the size divides by the scale
        let p = DesktopStart.extend(points: CGSize(width: 402.67, height: 829), scale: 3)
        XCTAssertEqual([p.width, p.height, p.scale], [402 * 3, 828 * 3, 3])
        XCTAssertEqual(p.width % (2 * p.scale), 0)
        XCTAssertEqual(p.height % (2 * p.scale), 0)
        XCTAssertNil(try body(p)["output"])
    }

    func testThePickIsKept() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "DesktopStartTests"))
        defaults.removePersistentDomain(forName: "DesktopStartTests")
        XCTAssertEqual(DesktopMode.remembered(defaults), .mirror, "the first time mirrors, as before")
        DesktopMode.extend.remember(defaults)
        XCTAssertEqual(DesktopMode.remembered(defaults), .extend)
        XCTAssertEqual(defaults.string(forKey: "desktop.mode"), "extend")
        DesktopMode.mirror.remember(defaults)
        XCTAssertEqual(DesktopMode.remembered(defaults), .mirror)
        defaults.set("sideways", forKey: "desktop.mode")
        XCTAssertEqual(DesktopMode.remembered(defaults), .mirror)
    }

    func testAnOldNightdrivesMirrorIsToldFromAnExtend() {
        let outputs = ["eDP-1", "DP-2"]
        let plain = Data(#"{"output": "eDP-1"}"#.utf8)
        XCTAssertTrue(DesktopStart.mirrored(answer: plain, output: "eDP-1", outputs: outputs))
        XCTAssertFalse(DesktopStart.mirrored(answer: plain, output: "HEADLESS-3", outputs: outputs))
        let said = Data(#"{"mode": "extend", "output": "HEADLESS-3"}"#.utf8)
        XCTAssertFalse(DesktopStart.mirrored(answer: said, output: "HEADLESS-3", outputs: outputs + ["HEADLESS-3"]))
    }
}

/// The Desktop's starts and closes (#4780): a close while a start is on its way must not leave the share it makes
final class ShareAttemptsTests: XCTestCase {
    func testAStartAnsweredIsUsed() {
        var a = ShareAttempts()
        let n = a.start()
        XCTAssertEqual(a.made(n), .use)
    }

    /// The close's stop may reach the computer before the start: the start's share is stopped once it comes
    func testAStartAnsweredAfterACloseIsStopped() {
        var a = ShareAttempts()
        let n = a.start()
        a.close()
        XCTAssertEqual(a.made(n), .stop)
        XCTAssertFalse(a.failed(n), "a failure after the close isn't shown")
    }

    /// Another start since (Try again, the app back in front): its own share mustn't be stopped
    func testAStartAnsweredAfterANewerOneIsLeft() {
        var a = ShareAttempts()
        let first = a.start()
        let second = a.start()
        XCTAssertEqual(a.made(first), .ignore)
        XCTAssertEqual(a.made(second), .use)
        XCTAssertFalse(a.failed(first))
    }

    /// Closed, then opened again before the first start's answer: the new start replaces it on the computer
    func testAStartAfterACloseAndAnotherStartIsLeft() {
        var a = ShareAttempts()
        let first = a.start()
        a.close()
        let second = a.start()
        XCTAssertEqual(a.made(first), .ignore)
        XCTAssertEqual(a.made(second), .use)
    }

    func testTheNewerOneClosedStopsOnlyIt() {
        var a = ShareAttempts()
        let first = a.start()
        let second = a.start()
        a.close()
        XCTAssertEqual(a.made(first), .ignore)
        XCTAssertEqual(a.made(second), .stop)
    }
}
