import UIKit

/// The page's Recorder view in the app (Nightdrive #5511, Companion's protocol.md › Recorder): `GET /api/recorder`,
/// `/api/recorder/NAME`, `/api/recorder/NAME/audio` and `POST /api/recorder/NAME/delete` are answered here, from the
/// recordings made in the app and the transcripts that came back (RecorderCopy), the computer on or off and with or
/// without a Hub: what was recorded here is only here until a computer has it. `POST /api/recorder/upload` is the
/// computer's (RecorderSender posts there), never the page's.
@MainActor
enum RecorderAPI {
    /// This device's folder in the Hub's `recorder-in`: its kind and a random id, made once ("iPhone-3f2a1c")
    static let deviceID: String = {
        let key = "recorder.device"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let kind = UIDevice.current.model.filter { $0.isLetter || $0.isNumber }
        let id = "\(kind.isEmpty ? "device" : kind)-\(UUID().uuidString.prefix(6).lowercased())"
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()

    static let copy: RecorderCopy = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // The kind and its id's first letters ("iPhone 3f2a"): two iPhones recording in the same minute get names of
        // their own, so a computer never takes one for the other and each finds its own transcript
        let kind = UIDevice.current.model.filter { $0.isLetter || $0.isNumber }
        let tag = deviceID.split(separator: "-").last.map { String($0.prefix(4)) } ?? ""
        return RecorderCopy(root: support.appendingPathComponent("Recordings", isDirectory: true),
                            folder: HubService.shared.engine.folder, deviceID: deviceID,
                            deviceName: "\(kind.isEmpty ? "Phone" : kind) \(tag)")
    }()

    static var hub: Bool { HubService.shared.hubURL != nil }

    static let write: RecorderCopy.Write = { path, data in
        try await HubService.shared.engine.write(RecorderInRule.collection, path, data)
    }

    /// The request's path after /api/recorder, decoded: [] the list, [NAME], [NAME, "audio"], [NAME, "delete"]
    private static func parts(_ path: String) -> [String]? {
        guard path == "/api/recorder" || path.hasPrefix("/api/recorder/") else { return nil }
        return path.dropFirst("/api/recorder".count).split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
    }

    static func handles(method: String, path: String) -> Bool {
        guard let p = parts(path), p.first != "upload" else { return false }
        switch (method, p.count) {
        case ("GET", 0), ("GET", 1): return true
        case ("GET", 2): return p[1] == "audio"
        case ("POST", 2): return p[1] == "delete"
        default: return false
        }
    }

    static func answer(method: String, path: String, range: String?) async -> InboxAPI.Answer {
        let p = parts(path) ?? []
        let copy = copy
        do {
            switch p.count {
            case 0:
                // One the app didn't live to save shows up as soon as the list is looked at (PhoneRecorder.rescue)
                await PhoneRecorder.shared.rescue(copy.root.appendingPathComponent(".recording.m4a"))
                await copy.settle(hub: hub, write: write)
                if !hub { RecorderSender.shared.kick() }
                return json(200, ["recordings": copy.list(), "installed": true])
            case 1:
                return json(200, try copy.show(p[0]))
            case _ where p[1] == "audio":
                guard let url = copy.audio(p[0]) else { return json(404, ["error": "Not recorded here"]) }
                return try InboxAPI.file(url, type: "audio/mp4", range: range)
            default:
                let engine = HubService.shared.engine
                try await copy.delete(p[0]) { path in await engine.remove(RecorderInRule.collection, path) }
                return json(200, ["deleted": p[0]])
            }
        } catch let e as RecorderCopy.Problem {
            return json(e.status, ["error": e.message])
        } catch {
            return json(500, ["error": "Recorder didn't answer: \(error.localizedDescription)"])
        }
    }

    private static func json(_ status: Int, _ value: [String: Any]) -> InboxAPI.Answer {
        InboxAPI.Answer(status: status, body: (try? JSONSerialization.data(withJSONObject: value)) ?? Data("{}".utf8))
    }
}
