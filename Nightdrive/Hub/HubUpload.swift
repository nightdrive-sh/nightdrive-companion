import Foundation

/// A big file sent to the Hub in pieces, going on where a break left it (protocol.md › Big files), as Nightdrive's
/// config/hub/lib/transfer.py's upload() (#5516). A phone's recording is some 29 MB an hour (64 kbit/s AAC), and the
/// Hub takes at most 64 MiB in one write: a longer one got 413 and stayed waiting. And a phone leaves its network, or
/// iOS ends the app, mid-file: the Hub keeps an unfinished upload and finds it again by its path and hash, so the next
/// sync asks it for the bytes it has and sends only the rest; this device keeps nothing of it.
///
/// A file over `big` goes this way when the Hub's Info has `uploads`; a Hub from before them gets a file up to
/// `wholeMax` as one write (HubSync's usual way), and a bigger one stays here (`too_large` in the status) until the Hub
/// is updated. The file is read a piece at a time, never held whole.
enum HubUpload {
    /// Bytes: a file over this goes in pieces (Nightdrive's transfer.BIG)
    static let big = 16 << 20
    /// The most a Hub takes in one write (protocol.md › Write a file)
    static let wholeMax = 64 << 20
    /// The most sent in one piece, or the Hub's `chunk` when less. Under the computer's 8 MiB: a piece must arrive
    /// within the session's 300 s (HubClient.makeSession), some 14 KB/s at this size, a phone's poor link included
    static let piece = 4 << 20
    /// Times an upload may go back to an earlier byte the Hub says it has (its 409's `received`), then the Hub's error:
    /// a Hub that kept answering so would have the upload loop for ever (Nightdrive's transfer.REWINDS, #5622)
    static let rewinds = 3

    /// The file changed (or went) while it was sent: the next sync sends it as it is then
    struct Changed: Error {}

    /// Sends the file at `file` as `path` on version `base`; answers as a write does (.conflict on 409, with the Hub's
    /// state from the headers alone: no content). Changed when the file isn't `hash` any more.
    static func send(_ hub: HubClient, _ collection: String, _ path: String, file: URL, size: Int, base: Int,
                     hash: String, piece: Int = HubUpload.piece) async throws -> HubWritten {
        for _ in 0..<2 {
            do {
                return try await attempt(hub, collection, path, file: file, size: size, base: base, hash: hash,
                                         piece: piece)
            } catch Gone.gone {
                continue        // gone meanwhile (a week unfinished, or committed by another device): from the start
            }
        }
        throw HubProblem.hub(status: 404, code: "not_found", message: "The Hub lost the upload twice")
    }

    private enum Gone: Error { case gone }

    /// The Hub's `received`, which must be a byte of the file: past its size, the protocol has none
    static func checked(_ received: Int, _ size: Int) throws -> Int {
        guard (0...size).contains(received) else {
            throw HubProblem.protocolError("The Hub says it has \(received) bytes of an upload of \(size)")
        }
        return received
    }

    private static func attempt(_ hub: HubClient, _ collection: String, _ path: String, file: URL, size: Int,
                                base: Int, hash: String, piece: Int) async throws -> HubWritten {
        let up = try await hub.uploadStart(collection, path, hash: hash, size: size)
        let step = max(1, min(piece, up.chunk ?? piece, hub.chunk ?? piece))
        var received = try checked(up.received, size)
        var rewinds = 0
        guard let f = try? FileHandle(forReadingFrom: file) else { throw Changed() }
        defer { try? f.close() }
        while received < size {
            try Task.checkCancellation()
            try f.seek(toOffset: UInt64(received))
            // Let go once sent, not at the upload's end (HubFolder.hash, #6043)
            guard let data = try autoreleasepool(invoking: { try f.read(upToCount: min(step, size - received)) }),
                  !data.isEmpty else {
                throw Changed()     // shorter than it was: changed since the scan
            }
            let sent = received
            received = try checked(try await hub.uploadPiece(up.upload, offset: sent, data), size)
            if received != sent + data.count {
                // Not the end of the piece sent: a 409 telling the bytes the Hub has. Gone on from there a few times;
                // a Hub that kept answering so (going back, or a byte forward per piece) would loop for ever
                rewinds += 1
                if rewinds > Self.rewinds {
                    throw HubProblem.protocolError("The Hub's upload of \(path) doesn't go forward")
                }
            }
        }
        do {
            return try await hub.uploadCommit(up.upload, base: base)
        } catch HubProblem.hub(status: 400, code: "bad_request", message: _) {
            // The bytes the Hub has aren't `hash` (the file changed while it was sent): the Hub dropped the upload
            throw Changed()
        } catch HubProblem.hub(status: 404, code: _, message: _) {
            throw Gone.gone
        }
    }
}

extension HubClient {
    struct UploadStarted: Decodable, Sendable {
        let upload: String
        let received: Int
        let size: Int?
        let chunk: Int?
    }

    private static func uploadTarget(_ id: String) -> String { "/v1/uploads/\(encode(id))" }

    /// A new upload of path, or the unfinished one of this path, hash and size with the bytes it already has
    func uploadStart(_ collection: String, _ path: String, hash: String, size: Int) async throws -> UploadStarted {
        let target = "/v1/c/\(Self.encode(collection))/uploads/" + path.split(separator: "/", omittingEmptySubsequences: false)
            .map { Self.encode($0) }.joined(separator: "/")
        let (status, _, data) = try await request("POST", target, body: Data(),
                                                  headers: ["Hub-Hash": hash, "Hub-Size": String(size)])
        guard status == 200 else { throw Self.error(status, data) }
        guard let up = try? JSONDecoder().decode(UploadStarted.self, from: data) else {
            throw HubProblem.hub(status: status, code: "?", message: "Not a Hub's answer")
        }
        return up
    }

    /// The bytes the Hub has of the upload after this piece; on 409 (offset) the bytes it had, to go on from
    func uploadPiece(_ upload: String, offset: Int, _ data: Data) async throws -> Int {
        let (status, _, body) = try await request("PUT", Self.uploadTarget(upload) + "?offset=\(offset)", body: data,
                                                  headers: ["Content-Type": "application/octet-stream"])
        struct Answer: Decodable { let received: Int }
        if status == 200 || status == 409, let a = try? JSONDecoder().decode(Answer.self, from: body) {
            return a.received
        }
        throw Self.error(status, body)
    }

    /// The upload made a write of its path on `base`; .conflict on 409 with the Hub's state from the headers alone
    func uploadCommit(_ upload: String, base: Int) async throws -> HubWritten {
        let (status, http, data) = try await request("POST", Self.uploadTarget(upload) + "/commit?base=\(base)",
                                                     body: Data())
        if status == 409 { throw HubProblem.conflict(Self.state(http, Data())) }
        guard status == 200 else { throw Self.error(status, data) }
        guard let w = try? JSONDecoder().decode(HubWritten.self, from: data) else {
            throw HubProblem.hub(status: status, code: "?", message: "Not a Hub's answer")
        }
        return w
    }
}
