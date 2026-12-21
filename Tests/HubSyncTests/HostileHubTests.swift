import Foundation
import XCTest

@testable import HubSync

/// A Hub made of a function: request → (status, headers, body). What it was asked is kept, in order.
final class StubHub: URLProtocol, @unchecked Sendable {
    typealias Answer = (status: Int, headers: [String: String], body: Data)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var answer: (URLRequest) -> Answer = { _ in (404, [:], Data()) }
    nonisolated(unsafe) private static var log: [String] = []

    static func serve(_ f: @escaping (URLRequest) -> Answer) {
        lock.withLock { answer = f; log = [] }
    }
    static var asked: [String] { lock.withLock { log } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let f = Self.lock.withLock { () -> (URLRequest) -> Answer in
            Self.log.append("\(request.httpMethod ?? "GET") \(url.path)" + (url.query.map { "?\($0)" } ?? ""))
            return Self.answer
        }
        let a = f(request)
        var headers = a.headers
        headers["Hub-Server"] = headers["Hub-Server"] ?? "stub"
        let response = HTTPURLResponse(url: url, statusCode: a.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: a.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static func client() -> HubClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubHub.self]
        return HubClient(base: URL(string: "http://hub.test")!, server: "stub", session: URLSession(configuration: config),
                         timeout: 5)
    }

    static func json(_ object: Any, status: Int = 200) -> Answer {
        let body = try! JSONSerialization.data(withJSONObject: object)
        return (status, ["Content-Type": "application/json", "Content-Length": String(body.count)], body)
    }
}

/// A hostile or broken Hub (Nightdrive #5622, the iOS half of config/hub/lib's hostile_test and transfer_test): a read
/// whose content isn't the listed one isn't agreed, an upload whose `received` doesn't go forward ends, and an answer
/// over the cap is refused. Each is the Hub's error (`protocol`), the sync stopped with nothing written or agreed.
final class HostileHubTests: XCTestCase {
    let rule = TasksRule()
    let path = "work/a.ics"

    func isProtocol(_ error: Error, file: StaticString = #filePath, line: UInt = #line) {
        guard case HubProblem.hub(status: 200, code: "protocol", message: _) = error else {
            return XCTFail("Not the Hub's protocol error: \(error)", file: file, line: line)
        }
    }

    // MARK: L3: a read's content against the list

    /// The Hub lists `listed` (version 2) and its read answers `read` at `version` with `hash` (its own by default)
    func serveRead(listed: String, read: String, version: Int, hash: String? = nil) {
        let listedHash = HubFolder.hash(Data(listed.utf8))
        let body = Data(read.utf8), readHash = hash ?? HubFolder.hash(body)
        StubHub.serve { req in
            switch req.url!.path {
            case "/v1/c/tasks/changes":
                return StubHub.json(["changes": [["path": self.path, "version": 2, "hash": listedHash,
                                                  "size": listed.utf8.count, "deleted": false]],
                                     "cursor": 2, "more": false])
            case "/v1/c/tasks/files/work/a.ics":
                return (200, ["Hub-Version": String(version), "Hub-Hash": readHash,
                              "Content-Length": String(body.count)], body)
            default:
                return StubHub.json(["error": "not_found", "message": "?"], status: 404)
            }
        }
    }

    func sync(_ folder: HubFolder) async throws -> HubReport {
        try await HubSync(hub: StubHub.client(), rule: rule, folder: folder).run(server: "stub", newest: 2)
    }

    func assertNothingAgreed(_ folder: HubFolder, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(folder.text(path), file: file, line: line)
        XCTAssertNil(HubManifest.load(folder, "tasks").entry(path), file: file, line: line)
    }

    func testAReadOfAnotherContentThanListedIsntAgreed() async throws {
        serveRead(listed: "listed", read: "another", version: 2)
        let folder = tempFolder()
        do {
            _ = try await sync(folder)
            XCTFail("agreed on another content than listed")
        } catch { isProtocol(error) }
        assertNothingAgreed(folder)
    }

    func testAnOlderVersionThanListedIsntAgreed() async throws {
        serveRead(listed: "listed", read: "older", version: 1)
        let folder = tempFolder()
        do {
            _ = try await sync(folder)
            XCTFail("agreed on an older version than listed")
        } catch { isProtocol(error) }
        assertNothingAgreed(folder)
    }

    func testABodyNotAsItsOwnHashIsntWritten() async throws {
        serveRead(listed: "listed", read: "tampered", version: 2, hash: HubFolder.hash(Data("listed".utf8)))
        let folder = tempFolder()
        do {
            _ = try await sync(folder)
            XCTFail("wrote a body that isn't its hash")
        } catch { isProtocol(error) }
        assertNothingAgreed(folder)
    }

    /// A write since the list was made: a newer version, its body its own hash, is taken
    func testANewerVersionWrittenSinceTheListIsTaken() async throws {
        serveRead(listed: "listed", read: "written since", version: 3)
        let folder = tempFolder()
        let r = try await sync(folder)
        XCTAssertEqual(r.fetched, 1)
        XCTAssertEqual(folder.text(path), "written since")
        XCTAssertEqual(HubManifest.load(folder, "tasks").entry(path)?.v, 3)
    }

    // MARK: L4: an upload's `received`

    /// The Hub takes the upload's start with `start` and answers each piece with `piece(offset, count)`
    func serveUpload(start: Int = 0, piece: @escaping (Int, Int) -> (Int, Int)) {
        StubHub.serve { req in
            let path = req.url!.path
            if path.hasPrefix("/v1/c/recorder-in/uploads/") {
                return StubHub.json(["upload": "u1", "received": start])
            }
            if path == "/v1/uploads/u1" {
                let offset = Int(req.url!.query!.split(separator: "=")[1])!
                let count = Int(req.value(forHTTPHeaderField: "Content-Length") ?? "0")!     // HubClient sets it
                let (status, received) = piece(offset, count)
                return StubHub.json(["received": received], status: status)
            }
            if path == "/v1/uploads/u1/commit" { return StubHub.json(["version": 1, "hash": "h", "changed": true]) }
            return StubHub.json(["error": "not_found", "message": "?"], status: 404)
        }
    }

    func send(_ size: Int) async throws -> HubWritten {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(UUID().uuidString)")
        try Data(repeating: 7, count: size).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        return try await HubUpload.send(StubHub.client(), "recorder-in", "iPhone/a.m4a", file: file, size: size, base: 0,
                                        hash: "h", piece: 10)
    }

    func testAnUploadGoesForward() async throws {
        serveUpload { offset, count in (200, offset + count) }
        let w = try await send(35)
        XCTAssertEqual(w.version, 1)
        XCTAssertEqual(StubHub.asked.filter { $0.hasPrefix("PUT") }.count, 4)
    }

    /// A 409 going back once (the Hub lost a piece) is followed
    func testARewindIsFollowed() async throws {
        var once = true
        serveUpload { offset, count in
            if offset == 20 && once { once = false; return (409, 10) }
            return (200, offset + count)
        }
        _ = try await send(35)
        // 0, 10, 20 (→ 10), 10, 20, 30
        XCTAssertEqual(StubHub.asked.filter { $0.hasPrefix("PUT") }.count, 6)
    }

    func testAShrinkingReceivedEnds() async throws {
        serveUpload { _, _ in (409, 0) }
        do {
            _ = try await send(35)
            XCTFail("an upload that never goes forward ended well")
        } catch { isProtocol(error) }
        XCTAssertEqual(StubHub.asked.filter { $0.hasPrefix("PUT") }.count, HubUpload.rewinds + 1)
    }

    /// A byte forward per piece would go on for as many pieces as the file has bytes
    func testACreepingReceivedEnds() async throws {
        serveUpload { offset, _ in (200, offset + 1) }
        do {
            _ = try await send(35)
            XCTFail("a creeping upload ended well")
        } catch { isProtocol(error) }
        XCTAssertEqual(StubHub.asked.filter { $0.hasPrefix("PUT") }.count, HubUpload.rewinds + 1)
    }

    func testAReceivedPastTheSizeIsRefused() async throws {
        serveUpload(start: 36) { offset, count in (200, offset + count) }
        do {
            _ = try await send(35)
            XCTFail("took a start past the file's end")
        } catch { isProtocol(error) }
        serveUpload { _, _ in (200, 1000) }
        do {
            _ = try await send(35)
            XCTFail("took a piece's answer past the file's end")
        } catch { isProtocol(error) }
        serveUpload(start: -1) { offset, count in (200, offset + count) }
        do {
            _ = try await send(35)
            XCTFail("took a negative start")
        } catch { isProtocol(error) }
    }

    // MARK: L2: an answer's size

    func get(_ answer: StubHub.Answer, cap: Int = 1000) async throws -> HubFileState {
        StubHub.serve { _ in answer }
        var client = StubHub.client()
        client.maxBody = cap
        return try await client.get("tasks", path)
    }

    func state(_ body: Data, length: String?) -> StubHub.Answer {
        var headers = ["Hub-Version": "1", "Hub-Hash": HubFolder.hash(body)]
        headers["Content-Length"] = length
        return (200, headers, body)
    }

    func testAnAnswerUnderTheCapIsRead() async throws {
        let body = Data(repeating: 1, count: 1000)
        var st = try await get(state(body, length: "1000"))
        XCTAssertEqual(st.body, body)
        st = try await get(state(body, length: nil))
        XCTAssertEqual(st.body, body)
    }

    func testAContentLengthOverTheCapIsRefused() async throws {
        do {
            _ = try await get(state(Data(repeating: 1, count: 10), length: "1001"))
            XCTFail("took a Content-Length over the cap")
        } catch { isProtocol(error) }
        do {
            _ = try await get(state(Data(repeating: 1, count: 10), length: "99999999999999999999999"))
            XCTFail("took a Content-Length past Int")
        } catch { isProtocol(error) }
    }

    func testABodyWithoutLengthOverTheCapIsRefused() async throws {
        do {
            _ = try await get(state(Data(repeating: 1, count: 1001), length: nil))
            XCTFail("read a body past the cap")
        } catch { isProtocol(error) }
    }

    func testTheCapIsAWholeWrite() {
        XCTAssertEqual(HubClient.maxBody, HubUpload.wholeMax)
    }
}
