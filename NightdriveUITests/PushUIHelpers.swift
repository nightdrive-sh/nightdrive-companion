import XCTest

/// What the notification tests share (PushUITests, RemindUITests adopt it; a protocol, as other UI tests have a shot()
/// of their own): the test computer's side door
/// (tools/push-computer.py), waiting for the app's subscription there, a reminder's button pressed, and the script's screenshots.
///
/// A screenshot is asked of the script by writing `<name>.want` in PUSH_SHOTS and waiting for `<name>.png`: simctl's
/// picture has the whole screen, the banner included.
@MainActor protocol PushUITesting: XCTestCase {
    var springboard: XCUIApplication { get }
}

extension PushUITesting {
    /// iOS's questions allowed (the second button, in any language) until the app, which registers at the relay and
    /// subscribes in the background, is on the computer. The questions are looked for all the while: on a simulator just
    /// made, a busy Mac shows the first one well after 10 s (#5814). Then until no more come (speech recognition's):
    /// one left open would keep the app in front.
    func allowAndWaitForSubscription(_ computer: String) {
        let deadline = Date.now.addingTimeInterval(90)
        var subscribed = false, quiet = Date.now
        while Date.now < deadline {
            let alert = springboard.alerts.firstMatch
            if alert.exists {
                print("push-ui: allowing \(alert.label)")
                alert.buttons.element(boundBy: 1).tap()
                quiet = .now
            } else if !subscribed, let subs = call(computer, "GET", "mock/subs")?["subs"] as? [Any], !subs.isEmpty {
                subscribed = true
                quiet = .now
            }
            if subscribed, Date.now.timeIntervalSince(quiet) > 3 { return }
            RunLoop.current.run(until: .now.addingTimeInterval(0.5))
        }
        shot("failed")
        XCTFail(subscribed ? "iOS kept asking" : "the app never subscribed on the computer")
    }

    /// A reminder sent, its banner held open, `press` pressed; the app given time to answer the computer
    func answer(_ computer: String, id: String, text: String, press: String, shots: Bool, host: String? = nil,
                forged: [String: Any]? = nil) {
        var message: [String: Any] = ["title": "Reminder", "body": text, "app": "remind", "remind": id]
        message["host"] = host
        message["forged"] = forged
        call(computer, "POST", "mock/hand", message)
        let banner = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text))
            .firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 20), "no banner for \(id)")
        if shots { shot("banner") }
        banner.press(forDuration: 1.5)
        let button = springboard.buttons[press]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "no \(press) on \(id)'s notification")
        for other in ["Done", "Later: 15 min", "Later: 1 h", "Tomorrow 9:00"] {
            XCTAssertTrue(springboard.buttons[other].exists, "no \(other) on \(id)'s notification")
        }
        if shots { shot("buttons") }
        print("push-ui: \(id) pressing \(press)")
        button.tap()
        RunLoop.current.run(until: .now.addingTimeInterval(4))
        if shots { shot("pressed") }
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
