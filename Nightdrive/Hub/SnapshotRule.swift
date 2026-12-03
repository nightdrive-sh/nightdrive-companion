import Foundation

/// Companion's copies through the Hub (Companion's protocol.md › The snapshot, The calendar copy): each computer writes
/// `companion/<host>/sessions.json` (its sessions, Nightdrive #4073) and `companion/<host>/calendar.json` (today's and
/// tomorrow's events, #4285) to the Hub when they change and before it sleeps or shuts down, and the app keeps a copy,
/// which the page shows read only while that computer is off (AppScheme's `/app/snapshot/<host>`, `/app/calendar/<host>`).
///
/// The app only reads them: it never writes a file of the collection, so it has nothing to send and nothing to merge.
/// A file deleted on the Hub goes to the kept folder's trash, as every rule's (the default).
struct SnapshotRule: HubRule {
    static let collection = "companion"
    static let file = "sessions.json"
    static let calendar = "calendar.json"
    /// The files a computer writes there, each the page's to read
    static let files: Set<String> = [file, calendar]

    let name = Self.collection

    func accept(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && Self.files.contains(String(parts[1]))
    }

    /// A computer's short name as Companion's state has it (`host`), safe as a path's segment
    static func isHost(_ host: String) -> Bool {
        !host.isEmpty && host.count <= 64 && !host.hasPrefix(".") &&
            host.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0) }
    }

    /// The file's path in the collection (the sessions' by default), or nil for a name that isn't a host's
    static func path(host: String, file: String = file) -> String? {
        isHost(host) && files.contains(file) ? "\(host)/\(file)" : nil
    }

    /// The copy of that computer's file as the page gets it (AppScheme), or nil when the app has none
    static func copy(in folder: HubFolder, host: String, file: String) -> Data? {
        guard let path = path(host: host, file: file) else { return nil }
        return HubFolder.read(folder.file(collection, path))
    }
}
