import JavaScriptCore
import XCTest

@testable import AppCore

/// The page in the web view gets no location (Nightdrive #5772)
final class NoGeolocationTests: XCTestCase {
    func testThePageIsRefused() throws {
        let js = try XCTUnwrap(JSContext())
        // As much of a page as the script needs; its own geolocation would answer
        js.evaluateScript("""
            var got = [], setTimeout = f => f();
            class Navigator { get geolocation() { return { getCurrentPosition: f => f("here"), watchPosition: f => f("here") }; } }
            var navigator = new Navigator();
            """)
        js.evaluateScript(NoGeolocation.script)
        js.evaluateScript("""
            navigator.geolocation.getCurrentPosition(p => got.push(p), e => got.push(e.code));
            navigator.geolocation.watchPosition(p => got.push(p), e => got.push(e.code));
            navigator.geolocation.getCurrentPosition(p => got.push(p));
            try { Object.defineProperty(Navigator.prototype, "geolocation", { get: () => 1 }); } catch { got.push("fixed"); }
            """)
        XCTAssertNil(js.exception)
        XCTAssertEqual(js.evaluateScript("got.join()")?.toString(), "1,1,fixed")
    }
}
