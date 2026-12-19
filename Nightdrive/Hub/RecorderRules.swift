import Foundation

/// The recordings made here going to a computer (Nightdrive #5511, Companion's protocol.md › Recorder), as Nightdrive's
/// config/hub/lib/recorder_in_rule.py has the collection: `recorder-in/<device>/NAME.m4a`, one folder per device.
///
/// - This device syncs only its own folder: another phone's recordings are never fetched here.
/// - A computer with Recorder takes one in and deletes it from the collection: that deletion is how this device knows
///   it was taken. Its file here is only the queue's copy (the recording stays in RecorderCopy's folder), so it is
///   simply removed, never kept in the kept folder's trash.
/// - Nothing to merge: each file is written once, here.
struct RecorderInRule: HubRule {
    static let collection = "recorder-in"

    let name = RecorderInRule.collection
    /// This device's folder in the collection (RecorderCopy.deviceID)
    let device: String

    func accept(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts[0] == device && parts[1].hasSuffix(".m4a") && !parts[1].hasPrefix(".")
    }

    func putAway(_ path: String, in folder: HubFolder) throws {
        HubFolder.remove(folder.file(name, path))
        HubFolder.tidy(folder.files(name), path)
    }
}

/// Recorder's own collection (Nightdrive's recorder_rule.py: a computer's ~/Recordings, NAME.wav with NAME.txt), of
/// which this device takes the transcripts alone: the WAVs (some 5.5 MB a minute) stay on the computers. The app never
/// writes here; a transcript deleted elsewhere (its recording deleted) just goes.
struct RecorderTextRule: HubRule {
    static let collection = "recorder"

    let name = RecorderTextRule.collection

    func accept(_ path: String) -> Bool {
        !path.contains("/") && !path.hasPrefix(".") && path.hasSuffix(".txt")
    }

    func putAway(_ path: String, in folder: HubFolder) throws {
        HubFolder.remove(folder.file(name, path))
    }
}
