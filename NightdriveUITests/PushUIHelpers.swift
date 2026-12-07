import XCTest

/// What the notification tests share (PushUITests, RemindUITests adopt it; a protocol, as other UI tests have a shot()
/// of their own): the test computer's side door
/// (tools/push-computer.py), waiting for the app's subscription there, and the script's screenshots.
///
/// A screenshot is asked of the script by writing `<name>.want` in PUSH_SHOTS and waiting for `<name>.png`: simctl's
/// picture has the whole screen, the banner included.
@MainActor protocol PushUITesting: XCTestCase {}

extension PushUITesting {
    /// The app registers at the relay and subscribes on the computer in the background
    func waitForSubscription(_ computer: String) {
        let deadline = Date.now.addingTimeInterval(30)
        while Date.now < deadline {
            if let subs = call(computer, "GET", "mock/subs")?["subs"] as? [Any], !subs.isEmpty { return }
            RunLoop.current.run(until: .now.addingTimeInterval(0.5))
        }
        XCTFail("the app never subscribed on the computer")
    }

    func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["PUSH_SHOTS"] else { return }
        let folder = URL(fileURLWithPath: dir)
        let png = folder.appending(path: "\(name).png")
        try? FileManager.default.removeItem(at: png)
        FileManager.default.createFile(atPath: folder.appending(path: "\(name).want").path, contents: nil)
        let end = Date.now.addingTimeInterval(15)
        while !FileManager.default.fileExists(atPath: png.path), Date.now < end {
            RunLoop.current.run(until: .now.addingTimeInterval(0.3))
        }
    }

    /// The test computer's side door (tools/push-computer.py): its JSON answer
    @discardableResult
    func call(_ base: String, _ method: String, _ path: String, _ body: [String: Any]? = nil) -> [String: Any]? {
        var req = URLRequest(url: URL(string: base)!.appending(path: path))
        req.httpMethod = method
        req.setValue("127.0.0.1:\(URL(string: base)!.port ?? 80)", forHTTPHeaderField: "Host")
        if let body { req.httpBody = try? JSONSerialization.data(withJSONObject: body) }
        let done = expectation(description: path)
        nonisolated(unsafe) var out: [String: Any]?
        URLSession.shared.dataTask(with: req) { data, _, _ in
            out = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 10)
        return out
    }
}
