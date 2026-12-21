import Foundation
import XCTest

@testable import DesktopStart

/// Where the Desktop connects with the start's password (#5623): the computer, by its name or a Tailscale address, and
/// nowhere else /api/vnc/start might name
final class ShareHostTests: XCTestCase {
    let machine = URL(string: "https://laptop.tailnet.ts.net:8443/")!

    func testTheComputerItself() {
        XCTAssertTrue(ShareHost.allowed("laptop.tailnet.ts.net", machine: machine))
        XCTAssertTrue(ShareHost.allowed("Laptop.Tailnet.TS.net", machine: machine))
    }

    func testATailscaleAddress() {
        // What Companion hands out: the computer's tailnet IPv4 (vncshare.py)
        for host in ["100.64.0.1", "100.101.102.103", "100.127.255.254", "fd7a:115c:a1e0::1", "[fd7a:115c:a1e0:ab12::5]"] {
            XCTAssertTrue(ShareHost.allowed(host, machine: machine), host)
        }
    }

    func testAnywhereElseIsRefused() {
        for host in ["192.168.1.20", "10.0.0.5", "100.63.255.255", "100.128.0.1", "8.8.8.8", "evil.example",
                     "laptop.tailnet.ts.net.evil.example", "other.tailnet.ts.net", "127.0.0.1", "localhost", "::1",
                     "fd7a:115c:a1e1::1", "2001:db8::1", "100.64.1", "0x64.0x40.0.1", ""] {
            XCTAssertFalse(ShareHost.allowed(host, machine: machine), host)
        }
    }

    func testLoopbackOnlyForAComputerOnLoopback() {
        let local = URL(string: "http://127.0.0.1:8471/")!
        for host in ["127.0.0.1", "localhost", "::1", "100.70.1.2"] {
            XCTAssertTrue(ShareHost.allowed(host, machine: local), host)
        }
        XCTAssertFalse(ShareHost.allowed("192.168.1.20", machine: local))
    }
}
