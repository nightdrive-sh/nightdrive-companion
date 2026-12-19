import AVFoundation

/// The recording under way and how it becomes a recording (#5514). PhoneRecorder records ADTS (`.recording.aac`), not
/// an m4a: ADTS frames itself, so a file the app never closed (killed while paused in the background, a crash) still
/// plays up to its last second or so, where an m4a gets its index (the moov) only at stop() and is unreadable without
/// it. Saved, it becomes an m4a again with no re-encoding (passthrough), the one form the rest knows: RecorderCopy, the
/// Hub's `recorder-in` and the computer's Recorder. Checked on the Mac (2026-12-20): AVAudioRecorder writes ADTS for
/// `.aac`, a file killed mid-recording or paused reads in afinfo and ffprobe, and it remuxes to m4a.
enum RecordingFile {
    /// Hidden names in the recordings' folder: not one of the list's until saved
    static let live = ".recording.aac"
    /// The m4a made at Save, there only until RecorderCopy takes it (or a recording of a build before #5514)
    static let made = ".recording.m4a"

    /// `aac` as an m4a at `m4a`, the sound untouched, its creation date kept (the recording's start, which names it).
    /// Returns its length in seconds.
    static func m4a(from aac: URL, to m4a: URL) async throws -> Double {
        try? FileManager.default.removeItem(at: m4a)
        let asset = AVURLAsset(url: aac)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw Failure.noExport
        }
        try await export.export(to: m4a, as: .m4a)
        if let date = created(aac) {
            try? FileManager.default.setAttributes([.creationDate: date], ofItemAtPath: m4a.path)
        }
        return try await seconds(m4a)
    }

    /// A file's length, or 0 when it doesn't play
    static func seconds(_ url: URL) async throws -> Double {
        let s = try await AVURLAsset(url: url).load(.duration).seconds
        return s.isFinite ? s : 0
    }

    static func created(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
    }

    enum Failure: LocalizedError {
        case noExport
        var errorDescription: String? { "the recording couldn't be made an m4a" }
    }
}
