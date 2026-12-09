import Foundation
import XCTest

@testable import AppCore

/// Where the web view may go (WebNavigation): the computer's page stays, other links leave for Safari, the rest nowhere
final class NavigationPolicyTests: XCTestCase {
    let machine = URL(string: "https://laptop.tailnet.ts.net:8443/")!

    func decide(_ s: String?, mainFrame: Bool = true) -> NavigationPolicy {
        NavigationPolicy.decide(s.flatMap(URL.init(string:)), mainFrame: mainFrame, machine: machine)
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

    func testAnythingElseGoesNowhere() {
        XCTAssertEqual(decide("javascript:alert(1)"), .cancel)
        XCTAssertEqual(decide("file:///etc/passwd"), .cancel)
        XCTAssertEqual(decide("sms:123"), .cancel)
        XCTAssertEqual(decide(nil), .cancel)
    }
}
