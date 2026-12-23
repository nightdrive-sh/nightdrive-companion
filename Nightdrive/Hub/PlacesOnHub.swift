import Foundation

/// This device's comings and goings left on the Hub when the computer doesn't answer (Nightdrive #5791, protocol.md ›
/// Places): `places/HOST/DEVICE.json` in the collection `remind`, each place's latest crossing the computer hasn't
/// done. The computer does what is in it at its next sync and takes the file away.
///
/// Written straight to the Hub, not through the app's copy, as a reminder's answer is (RemindAnswer): a crossing comes
/// with the app in the background. It needs no service.json: only that computer reads it.
struct PlacesOnHub: Codable, Equatable, Sendable {
    struct Crossing: Codable, Equatable, Sendable {
        /// arrive | leave
        let event: String
        /// Unix seconds
        let made: Int
        var left: Int?
    }

    static let collection = "remind"
    /// Seconds a request may take: iOS gives a crossing about half a minute, and the computer had its share
    static let timeout: TimeInterval = 8
    /// Times a write is made again on the version the Hub has by then
    static let tries = 4

    let device: String
    /// By the place's name
    var places: [String: Crossing]

    static func path(host: String, device: String) -> String { "places/\(host)/\(device).json" }

    /// A part of the path as the computer takes it: nothing else gets into it
    static func isName(_ s: String) -> Bool {
        (1...64).contains(s.utf8.count) && s.utf8.allSatisfy {
            (0x30...0x39).contains($0) || (0x41...0x5a).contains($0) || (0x61...0x7a).contains($0) || $0 == 0x2d || $0 == 0x5f
        }
    }

    /// This over what is there: a place's newer crossing wins, and one the computer hasn't done yet of a place this
    /// says nothing of stays (it is no longer kept here)
    func over(_ there: PlacesOnHub?) -> PlacesOnHub {
        var out = self
        for (place, c) in there?.places ?? [:] where c.made > out.places[place]?.made ?? 0 { out.places[place] = c }
        return out
    }

    /// The client is to have the Hub's id the computer named: another Hub's answer is an error, not a place to leave it
    func send(to hub: HubClient, host: String) async throws {
        guard Self.isName(host), Self.isName(device) else {
            throw HubProblem.hub(status: 0, code: "bad_name", message: "\(host)/\(device)")
        }
        // Its id before anything is written: a write is on that Hub by the time its answer tells which one it was
        guard let id = hub.server, try await hub.info().server == id else {
            throw HubProblem.serverChanged("Not the computer's Hub")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var body = try encoder.encode(self), base = 0, tries = Self.tries, again = true
        while true {
            do {
                _ = try await hub.put(Self.collection, Self.path(host: host, device: device), body, base: base,
                                      hash: HubFolder.hash(body))
                return
            } catch HubProblem.conflict(let there) {
                tries -= 1
                if tries == 0 { throw HubProblem.conflict(there) }
                base = there.version
                let old = there.deleted ? nil : try? JSONDecoder().decode(PlacesOnHub.self, from: there.body)
                body = try encoder.encode(over(old))
            } catch HubProblem.offline where again {
                // Its word on a write it took may have been lost: the same content again is fine with the Hub
                again = false
            }
        }
    }
}
