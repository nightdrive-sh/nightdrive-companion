import AVFoundation
import UIKit

/// The app's own recorder (Nightdrive #5511), the page's Record, Pause, Go on and Save through RecorderBridge: AAC in
/// an m4a, mono at 64 kbit/s (about half a megabyte a minute, where the desktop's 48 kHz WAV is 5.5), which the
/// computer converts for Recorder. Native, as a page can't record in the background: with the audio background mode
/// (Info.plist) it goes on with the screen locked or another app in front.
///
/// - A call or Siri (the session's interruption) pauses it; Go on carries on in the same file, as the desktop's does.
/// - Save closes the file and hands it to RecorderCopy, named by when it began, which keeps it and sends it on (the
///   Hub's queue, or RecorderSender to the computer).
/// - Its state goes to `changed` at each step and four times a second while it records: the page's time and level.
@MainActor
final class PhoneRecorder: NSObject {
    static let shared = PhoneRecorder()

    enum State: String { case idle, recording, paused }

    struct Snapshot {
        var state: State
        var seconds: Double
        var level: Double       // 0–1, the last quarter second's loudness
        var name: String
        var error = ""
    }

    static let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: 64_000, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
    ]
    static let shortest: Double = 1         // seconds: anything shorter was a slip of the finger, not kept
    private static let tick: TimeInterval = 0.25

    private(set) var state: State = .idle
    private var recorder: AVAudioRecorder?
    private var began = Date()
    private var file: URL?
    private var timer: Timer?
    private var error = ""
    /// Every snapshot, for the page (RecorderBridge)
    var changed: (Snapshot) -> Void = { _ in }

    /// Something is being recorded or waits paused: the audio session stays active (Dictation leaves it so)
    var busy: Bool { state != .idle }

    override init() {
        super.init()
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                               queue: .main) { [weak self] note in
            let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
            MainActor.assumeIsolated { if began { self?.interrupted() } }
        }
    }

    var snapshot: Snapshot {
        var level = 0.0
        if state == .recording, let recorder {
            recorder.updateMeters()
            // -50 dB and below is silence, 0 dB the loudest
            level = max(0, min(1, (Double(recorder.averagePower(forChannel: 0)) + 50) / 50))
        }
        return Snapshot(state: state, seconds: recorder?.currentTime ?? 0, level: level, name: "", error: error)
    }

    private func tell() {
        changed(snapshot)
        error = ""
    }

    func start() async {
        guard state == .idle else { return tell() }
        guard await AVAudioApplication.requestRecordPermission() else {
            error = "Nightdrive may not use the microphone: allow it in Settings › Nightdrive."
            return tell()
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)
            let dir = RecorderAPI.copy.root
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(".recording.m4a")      // hidden: not one of the list's until saved
            await rescue(url)
            let r = try AVAudioRecorder(url: url, settings: Self.settings)
            r.isMeteringEnabled = true
            guard r.record() else { throw RecorderError.wouldNotStart }
            recorder = r
            file = url
            began = Date()
            state = .recording
            startTicking()
        } catch {
            self.error = "It didn't start recording: \(error.localizedDescription)"
        }
        tell()
    }

    func pause() {
        guard state == .recording else { return tell() }
        recorder?.pause()
        state = .paused
        stopTicking()
        tell()
    }

    func resume() {
        guard state == .paused, let recorder else { return tell() }
        try? AVAudioSession.sharedInstance().setActive(true)
        if recorder.record() {
            state = .recording
            startTicking()
        } else {
            error = "It didn't go on recording."
        }
        tell()
    }

    func save() async {
        guard state != .idle, let recorder, let file else { return tell() }
        let seconds = recorder.currentTime
        recorder.stop()
        stopTicking()
        self.recorder = nil
        self.file = nil
        state = .idle
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        if seconds >= Self.shortest {
            do {
                try await RecorderAPI.copy.add(file, seconds: seconds, at: began, hub: RecorderAPI.hub,
                                               write: RecorderAPI.write)
                RecorderSender.shared.kick()
            } catch {
                // The file stays as .recording.m4a: the next Record (rescue) keeps it
                self.error = "It wasn't saved yet: \(error.localizedDescription). It is kept, and saved at the next Record."
            }
        } else {
            try? FileManager.default.removeItem(at: file)
        }
        tell()
    }

    /// A recording the app didn't live to save (killed while paused in the background, a crash): kept as a recording
    /// when it still plays, else moved aside to "Cut off" in the recordings' folder, never deleted (Nightdrive #5511)
    func rescue(_ url: URL) async {
        guard state == .idle, FileManager.default.fileExists(atPath: url.path) else { return }
        let asset = AVURLAsset(url: url)
        let seconds = (try? await asset.load(.duration).seconds) ?? 0
        let made = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        if seconds.isFinite, seconds >= Self.shortest,
           (try? await RecorderAPI.copy.add(url, seconds: seconds, at: made, hub: RecorderAPI.hub,
                                            write: RecorderAPI.write)) != nil {
            RecorderSender.shared.kick()
            return
        }
        let aside = RecorderAPI.copy.root.appendingPathComponent("Cut off", isDirectory: true)
        try? FileManager.default.createDirectory(at: aside, withIntermediateDirectories: true)
        let stamp = Int(made.timeIntervalSince1970)
        try? FileManager.default.moveItem(at: url, to: aside.appendingPathComponent("recording-\(stamp).m4a"))
    }

    private func interrupted() {
        guard state == .recording else { return }
        state = .paused             // iOS paused the recorder itself
        stopTicking()
        tell()
    }

    private func startTicking() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.tick, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.changed(self.snapshot)
            }
        }
    }

    private func stopTicking() {
        timer?.invalidate()
        timer = nil
    }

    enum RecorderError: LocalizedError {
        case wouldNotStart
        var errorDescription: String? { "the microphone is in use" }
    }
}
