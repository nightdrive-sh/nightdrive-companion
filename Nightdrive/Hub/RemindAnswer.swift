import Foundation

/// A reminder's Done or Later written to the Hub, when its computer doesn't answer (Nightdrive #5734, protocol.md ›
/// Push › Through the Hub): `answers/HOST/ID.json` in the Hub's collection `remind`. The computer does it at its next
/// sync, before it shows a late reminder, and takes the file away; until then the reminders' service on the Hub's
/// machine goes by it (Done: not told any more, Later: told at its new time).
///
/// Written straight to the Hub, not through the app's copy: a press comes with the app in the background, where the
/// copy's sync may not run, and a press that didn't get anywhere is told to the user at once.
struct RemindAnswer: Codable, Equatable, Sendable {
    static let collection = "remind"
    /// Seconds a request may take: iOS gives a notification's press about half a minute, and the computer had its share
    static let timeout: TimeInterval = 8
    /// Times a write is made again on the version the Hub has by then
    static let tries = 4

    let id: String
    /// done | later
    let action: String
    /// Later's new time, Unix seconds by this device's clock; nil for Done
    let at: Int?
    /// The notification's body, which the service tells at Later's time if the computer still sleeps
    let message: String
    /// When it was pressed, Unix seconds
    let made: Int

    /// later: the new time; nil for Done
    init(id: String, later: Date?, message: String, made: Date) {
        self.id = id
        action = later == nil ? "done" : "later"
        at = later.map { Int($0.timeIntervalSince1970) }
        self.message = message
        self.made = Int(made.timeIntervalSince1970)
    }

    func path(host: String) -> String { "answers/\(host)/\(id).json" }

    /// Writes it over the one there, if any. One pressed later than this (the watch's, another device's) stays: that
    /// is the newer word, and this one has nothing left to say. Only to the Hub whose reminders are on: another's, or
    /// one where they were turned off since the notification, would take it and nobody would read it.
    func send(to hub: HubClient, host: String) async throws {
        try await Self.checkService(hub)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let body = try encoder.encode(self)
        var base = 0, tries = Self.tries, again = true
        while true {
            do {
                _ = try await hub.put(Self.collection, path(host: host), body, base: base, hash: HubFolder.hash(body))
                return
            } catch HubProblem.conflict(let there) {
                struct Made: Decodable { let made: Double }
                if !there.deleted, let other = try? JSONDecoder().decode(Made.self, from: there.body),
                   other.made > Double(made) { return }
                tries -= 1
                if tries == 0 { throw HubProblem.conflict(there) }
                base = there.version
            } catch HubProblem.offline where again {
                // It answered a moment ago: its word on a write it took may have been lost. The same content again is
                // fine with the Hub, on any version
                again = false
            }
        }
    }

    /// service.json (Nightdrive's remind_hub.on): the reminders are on, and on the Hub that answers
    private static func checkService(_ hub: HubClient) async throws {
        struct Service: Decodable { let on: Bool; let hub: String }
        let (status, http, data) = try await hub.request("GET", HubClient.fileTarget(collection, "service.json"))
        guard status == 200, let s = try? JSONDecoder().decode(Service.self, from: data), s.on,
              s.hub == http.value(forHTTPHeaderField: "Hub-Server") else {
            throw HubProblem.hub(status: status, code: "no_service", message: "This Hub's reminders aren't on")
        }
    }
}
