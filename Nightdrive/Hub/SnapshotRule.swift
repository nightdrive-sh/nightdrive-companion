import Foundation

/// Companion's sessions' snapshot (Nightdrive #4073, Companion's protocol.md › The snapshot): each computer writes
/// `companion/<host>/sessions.json` to the Hub when its sessions change and before it sleeps or shuts down, and the
/// app keeps a copy, which the page shows read only while that computer is off (AppScheme's `/app/snapshot/<host>`).
///
/// The app only reads it: it never writes a file of the collection, so it has nothing to send and nothing to merge.
/// A file deleted on the Hub goes to the kept folder's trash, as every rule's (the default).
struct SnapshotRule: HubRule {
    static let collection = "companion"
    static let file = "sessions.json"

    let name = Self.collection

    func accept(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts[1] == Self.file
    }

    /// A computer's short name as Companion's state has it (`host`), safe as a path's segment
    static func isHost(_ host: String) -> Bool {
        !host.isEmpty && host.count <= 64 && !host.hasPrefix(".") &&
            host.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0) }
    }

    /// The snapshot's path in the collection, or nil for a name that isn't a host's
    static func path(host: String) -> String? {
        isHost(host) ? "\(host)/\(file)" : nil
    }
}
