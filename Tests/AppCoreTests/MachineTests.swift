import Foundation
import XCTest

@testable import AppCore

/// A computer's address as the user types it, and whose page is the computer's: what stays in the app and what gets
/// the microphone and the speech bridge (WKSecurityOrigin.belongs, MicrophonePermission, SpeechBridge)
final class MachineTests: XCTestCase {
    let machine = URL(string: "https://laptop.tailnet.ts.net:8443/")!

    func address(_ text: String) -> String? {
        try? Machine.address(from: text).get().absoluteString
    }

    func problem(_ text: String) -> Machine.Problem? {
        if case .failure(let p) = Machine.address(from: text) { return p }
        return nil
    }

    func testAnAddressGetsHTTPSAndCompanionsPort() {
        XCTAssertEqual(address("laptop.tailnet.ts.net"), "https://laptop.tailnet.ts.net:8443/")
        XCTAssertEqual(address("  Laptop.Tailnet.ts.net \n"), "https://laptop.tailnet.ts.net:8443/")
        XCTAssertEqual(address("https://laptop.tailnet.ts.net"), "https://laptop.tailnet.ts.net:8443/")
        XCTAssertEqual(address("https://laptop.tailnet.ts.net:9000/x"), "https://laptop.tailnet.ts.net:9000/x")
        XCTAssertEqual(address("http://127.0.0.1:8471"), "http://127.0.0.1:8471/")    // the simulator's demo
    }

    func testWhatIsNoAddress() {
        XCTAssertEqual(problem("   "), .empty)
        XCTAssertEqual(problem("laptop"), .shortName)
        XCTAssertEqual(problem("http://laptop.tailnet.ts.net:8443"), .notHTTPS)
        XCTAssertEqual(problem("http://127.0.0.1"), .notHTTPS, "plain http only with the demo's port")
        XCTAssertEqual(problem("http://example.com:80"), .notHTTPS)
        XCTAssertEqual(problem("ftp://laptop.tailnet.ts.net"), .notHTTPS)
        XCTAssertEqual(problem("https://"), .invalid)
    }

    func testTheComputersOwnPagesAreSameOrigin() {
        let same = ["https://laptop.tailnet.ts.net:8443/", "https://LAPTOP.tailnet.ts.net:8443/x?y#z",
                    "nightdrive://laptop.tailnet.ts.net-8443/", "nightdrive://laptop.tailnet.ts.net-8443/tasks.html"]
        for s in same { XCTAssertTrue(Machine.isSameOrigin(URL(string: s), as: machine), s) }
        let other = ["https://laptop.tailnet.ts.net/", "https://laptop.tailnet.ts.net:9000/",
                     "http://laptop.tailnet.ts.net:8443/", "https://desktop.tailnet.ts.net:8443/",
                     "https://laptop.tailnet.ts.net.evil.example:8443/", "nightdrive://desktop.tailnet.ts.net-8443/",
                     "nightdrive://laptop.tailnet.ts.net-443/", "nightdrive://laptop.tailnet.ts.net-8443:1/",
                     "about:blank"]
        for s in other { XCTAssertFalse(Machine.isSameOrigin(URL(string: s), as: machine), s) }
        XCTAssertFalse(Machine.isSameOrigin(nil, as: machine))
    }

    func testTheDefaultPortIsTheSchemes() {
        let plain = URL(string: "https://laptop.tailnet.ts.net/")!
        XCTAssertTrue(Machine.isSameOrigin(URL(string: "https://laptop.tailnet.ts.net:443/"), as: plain))
        XCTAssertTrue(Machine.isSameOrigin(URL(string: "nightdrive://laptop.tailnet.ts.net-443/"), as: plain))
    }

    /// As WKSecurityOrigin gives it: the protocol, the host, the port 0 for the scheme's default
    func testASecurityOriginBelongs() {
        XCTAssertTrue(Machine.isOrigin(scheme: "https", host: "laptop.tailnet.ts.net", port: 8443, of: machine))
        XCTAssertTrue(Machine.isOrigin(scheme: "nightdrive", host: "laptop.tailnet.ts.net-8443", port: 0, of: machine))
        XCTAssertTrue(Machine.isOrigin(scheme: "https", host: "x.ts.net", port: 0, of: URL(string: "https://x.ts.net/")!))
        XCTAssertFalse(Machine.isOrigin(scheme: "https", host: "laptop.tailnet.ts.net", port: 0, of: machine))
        XCTAssertFalse(Machine.isOrigin(scheme: "http", host: "laptop.tailnet.ts.net", port: 8443, of: machine))
        XCTAssertFalse(Machine.isOrigin(scheme: "https", host: "evil.example", port: 8443, of: machine))
        XCTAssertFalse(Machine.isOrigin(scheme: "nightdrive", host: "evil.example-8443", port: 0, of: machine))
        XCTAssertFalse(Machine.isOrigin(scheme: "nightdrive", host: "laptop.tailnet.ts.net-8443", port: 80, of: machine))
        XCTAssertFalse(Machine.isOrigin(scheme: "", host: "", port: 0, of: machine))
    }

    func testEachComputerHasAnAppOriginOfItsOwn() {
        XCTAssertEqual(Machine.appURL(machine).absoluteString, "nightdrive://laptop.tailnet.ts.net-8443/")
        XCTAssertEqual(Machine.appURL(URL(string: "https://Desk.ts.net/")!).absoluteString, "nightdrive://desk.ts.net-443/")
    }
}
