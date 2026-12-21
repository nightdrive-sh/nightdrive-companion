import Foundation
import XCTest

@testable import AppCore

/// Where the web view may go (WebNavigation): the computer's page stays, other links leave for Safari, the rest nowhere
final class NavigationPolicyTests: XCTestCase {
    let machine = URL(string: "https://laptop.tailnet.ts.net:8443/")!

    func decide(_ s: String?, mainFrame: Bool = true, tapped: Bool = true) -> NavigationPolicy {
        NavigationPolicy.decide(s.flatMap(URL.init(string:)), mainFrame: mainFrame, tapped: tapped, machine: machine)
    }

    func testTheComputersPageStays() {
        XCTAssertEqual(decide("nightdrive://laptop.tailnet.ts.net-8443/"), .allow)
        XCTAssertEqual(decide("https://laptop.tailnet.ts.net:8443/api/state"), .allow)
        XCTAssertEqual(decide("about:blank"), .allow)
    }

    func testAFrameLoadsAsItLikes() {
        XCTAssertEqual(decide("https://www.youtube.com/embed/x", mainFrame: false), .allow)
    }

    func testOtherLinksLeaveTheApp() {
        for s in ["https://example.com/", "http://example.com/", "mailto:a@example.com", "tel:+358401234567",
                  "HTTPS://example.com/", "https://laptop.tailnet.ts.net/", "nightdrive://desktop.tailnet.ts.net-8443/x"] {
            let want: NavigationPolicy = s.hasPrefix("nightdrive") ? .cancel : .openOutside(URL(string: s)!)
            XCTAssertEqual(decide(s), want, s)
        }
    }

    /// A script's `location = …` or window.open (#5623): nothing opens outside the app, the page stays
    func testOnlyATappedLinkLeavesTheApp() {
        for s in ["https://example.com/", "mailto:a@example.com", "tel:+358401234567"] {
            XCTAssertEqual(decide(s, tapped: false), .cancel, s)
            XCTAssertNil(NavigationPolicy.outsideLink(URL(string: s), tapped: false), s)
            XCTAssertEqual(NavigationPolicy.outsideLink(URL(string: s), tapped: true), URL(string: s), s)
        }
        // The page's own script navigations (boot.js's retry, reload.js's computer) still go
        XCTAssertEqual(decide("nightdrive://laptop.tailnet.ts.net-8443/?retry=1", tapped: false), .allow)
        XCTAssertEqual(decide("https://laptop.tailnet.ts.net:8443/", tapped: false), .allow)
        XCTAssertEqual(decide("https://www.youtube.com/embed/x", mainFrame: false, tapped: false), .allow)
    }

    func testAnythingElseGoesNowhere() {
        XCTAssertEqual(decide("javascript:alert(1)"), .cancel)
        XCTAssertEqual(decide("file:///etc/passwd"), .cancel)
        XCTAssertEqual(decide("sms:123"), .cancel)
        XCTAssertEqual(decide(nil), .cancel)
    }
}
