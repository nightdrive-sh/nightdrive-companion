import JavaScriptCore
import XCTest

@testable import AppCore

/// The page's side of "where I am" (Nightdrive #6022): each ask has its own answer, once
final class HereScriptTests: XCTestCase {
    private func page() throws -> JSContext {
        let js = try XCTUnwrap(JSContext())
        js.evaluateScript("var posted = [], got = [], window = { webkit: { messageHandlers: { \(HereScript.handlerName): { postMessage: m => posted.push(m) } } } };")
        return js
    }

    func testEachAskGetsItsOwnAnswer() throws {
        let js = try page()
        js.evaluateScript("""
            var { here, answer } = \(HereScript.source);
            here.ask().then(a => got.push("first " + a.error));
            here.ask().then(a => got.push("second " + a.lat + " " + ("id" in a)));
            """)
        // Out of order, one twice, and one nobody asked for (a page before this one's)
        js.evaluateScript("answer({ id: 2, lat: 1.5 }); answer({ id: 2, lat: 9 }); answer({ id: 7 }); answer({ id: 1, error: 'denied' });")
        XCTAssertNil(js.exception)
        XCTAssertEqual(js.evaluateScript("JSON.stringify(posted)")?.toString(), #"[{"id":1,"op":"ask"},{"id":2,"op":"ask"}]"#)
        XCTAssertEqual(js.evaluateScript("got.join()")?.toString(), "second 1.5 false,first denied")
    }

    func testWithoutTheAppsSideThereIsNone() throws {
        let js = try XCTUnwrap(JSContext())
        js.evaluateScript("var window = {}; var { here, answer } = \(HereScript.source);")
        XCTAssertNil(js.exception)
        XCTAssertEqual(js.evaluateScript("typeof here + typeof answer")?.toString(), "undefinedundefined")
    }
}
