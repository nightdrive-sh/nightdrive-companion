import AVFoundation
import Speech

/// Native dictation: Apple's speech recognition (SFSpeechRecognizer, the keyboard's) on the microphone, for the page's
/// hold-to-talk buttons through SpeechBridge. One listening at a time; it reports what it hears as it goes and ends
/// once, however it ends (stop, abort, an error, the recognizer's own time limit).
///
/// The callbacks of Speech and AVAudioEngine come on their own queues: they are set up in nonisolated functions and
/// come back to the main actor with plain values. A closure made on the main actor and called elsewhere would trip
/// Swift 6's isolation check and crash.
@MainActor
final class Dictation {
    enum Event {
        case started
        case heard(String, final: Bool)
        case failed(String)     // the Web Speech API's error names: not-allowed, no-speech, network, ...
        case ended
    }

    private let input = EngineInput()
    private lazy var audio = AudioTap(input)
    /// The engine's configuration changed (a route: AirPods in or out): it has stopped by itself
    nonisolated(unsafe) private var routeObserver: (any NSObjectProtocol)?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var report: ((Event) -> Void)?
    private var listening = false
    private var generation = 0      // a start whose permission came after another start (or abort) does nothing

    /// Words the page's talk is full of, spelled as they should come out
    private static let vocabulary = ["Nightdrive", "Companion", "Claude", "Deck", "Ferry"]

    var isActive: Bool { report != nil }

    init() {
        routeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: input.engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.routeChanged() }
        }
    }

    deinit {
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
    }

    /// Starts listening in `lang` (a BCP 47 tag such as fi-FI; "fi" alone finds the language's first locale).
    /// Any listening before it ends first.
    func start(lang: String, report: @escaping (Event) -> Void) {
        abort()
        self.report = report
        generation += 1
        let mine = generation
        Task {
            let allowed = await Self.authorize()
            guard mine == generation, isActive else { return }     // let go, or started again, while iOS asked
            guard allowed else { return fail("not-allowed") }
            guard let recognizer = Self.recognizer(for: lang) else { return fail("language-not-supported") }
            guard recognizer.isAvailable else { return fail("network") }
            do {
                try begin(with: recognizer)
            } catch {
                fail("audio-capture")
            }
        }
    }

    /// Let go: no more sound; the recognizer gives its final words, then it ends
    func stop() {
        guard listening else { return abort() }
        listening = false
        stopAudio()
        request?.endAudio()
    }

    /// Ends now, without the final words
    func abort() {
        guard isActive else { return }
        task?.cancel()
        end()
    }

    /// Asks for speech recognition once, when the app first needs it (the microphone the app already has, for the page)
    static func authorize() async -> Bool {
        let speech = await speechAuthorization()
        guard speech == .authorized else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }

    // MARK: - Listening

    private func begin(with recognizer: SFSpeechRecognizer) throws {
        PodcastPlayer.shared.hold(true)         // the app's own podcast isn't lowered as another app's is
        let session = AVAudioSession.sharedInstance()
        // playAndRecord, so that sound the page or another app plays is lowered rather than stopped
        try session.setCategory(.playAndRecord, mode: .default, options: [.duckOthers, .defaultToSpeaker])
        try session.setActive(true)

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true          // as the keyboard's dictation does
        // Names the recognizer doesn't know: without them "Nightdrive" came out as "Knight Drive"
        request.contextualStrings = Self.vocabulary
        self.request = request

        input.request = request
        try audio.start()       // on a failure the tap is off again: the next start can put it on (#4780)
        listening = true
        task = Self.recognize(request, with: recognizer) { [weak self] text, final, error in
            Task { @MainActor in self?.received(text: text, final: final, error: error) }
        }
        report?(.started)
    }

    /// The engine stopped by itself as the route changed: no more sound comes, so it ends as a let-go does, with the
    /// words heard so far; the next start finds the tap off
    private func routeChanged() {
        if listening { stop() } else { audio.stop() }
    }

    private func received(text: String?, final: Bool, error: String?) {
        guard isActive else { return }
        if let text { report?(.heard(text, final: final)) }
        if let error { report?(.failed(error)) }
        if final || error != nil { end() }
    }

    private func fail(_ error: String) {
        report?(.failed(error))
        end()
    }

    /// Ends once: the sound off, the recognizer let go, the audio session given back to other apps
    private func end() {
        let report = self.report
        self.report = nil
        listening = false
        stopAudio()
        task = nil
        request = nil
        // Not while the app's recorder has it (#5511): deactivated, the session would stop that recording
        if !PhoneRecorder.shared.busy {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        PodcastPlayer.shared.hold(false)
        report?(.ended)
    }

    private func stopAudio() {
        audio.stop()
        input.request = nil
    }

    // MARK: - Off the main actor

    private nonisolated static func speechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let now = SFSpeechRecognizer.authorizationStatus()
        guard now == .notDetermined else { return now }
        #if DEBUG
        // tools/tasks-sim.sh, refresh-sim.sh, start-sim.sh: no permission's alert over the screenshots (simctl can't
        // grant this one)
        if UserDefaults.standard.bool(forKey: "tasksprobe") || UserDefaults.standard.bool(forKey: "notesprobe")
            || UserDefaults.standard.bool(forKey: "inboxprobe")
            || UserDefaults.standard.bool(forKey: "refreshprobe")
            || UserDefaults.standard.bool(forKey: "startprobe") { return .denied }
        #endif
        return await withCheckedContinuation { done in
            SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0) }
        }
    }

    fileprivate nonisolated static func tap(_ input: AVAudioInputNode, into request: SFSpeechAudioBufferRecognitionRequest) {
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
    }

    private nonisolated static func recognize(
        _ request: SFSpeechAudioBufferRecognitionRequest,
        with recognizer: SFSpeechRecognizer,
        _ handler: @escaping @Sendable (String?, Bool, String?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            handler(result?.bestTranscription.formattedString, result?.isFinal ?? false, error.map(errorName))
        }
    }

    /// Speech's errors as the Web Speech API names them, which the page already knows (web/speech.js shows all but
    /// aborted and no-speech)
    private nonisolated static func errorName(_ error: Error) -> String {
        let e = error as NSError
        switch (e.domain, e.code) {
        case ("kAFAssistantErrorDomain", 1110): return "no-speech"
        case ("kAFAssistantErrorDomain", 216), ("kAFAssistantErrorDomain", 301),
             ("kLSRErrorDomain", 301): return "aborted"     // cancelled: by abort(), or a new listening
        case ("kAFAssistantErrorDomain", 1101), ("kAFAssistantErrorDomain", 1107): return "no-speech"
        case (NSURLErrorDomain, _), ("kAFAssistantErrorDomain", 1100...1199): return "network"
        default: return "speech-\(e.code)"
        }
    }

    /// The recognizer for a language tag: the exact one, else the language's own country's (fi → fi-FI), else its
    /// first supported locale; English is en-US
    private nonisolated static func recognizer(for lang: String) -> SFSpeechRecognizer? {
        let tag = lang.replacingOccurrences(of: "_", with: "-")
        if tag.contains("-"), let exact = SFSpeechRecognizer(locale: Locale(identifier: tag)) { return exact }
        let language = Locale(identifier: tag).language.languageCode?.identifier ?? tag
        let preferred = ["en": "en-US"][language] ?? "\(language)-\(language.uppercased())"
        if let own = SFSpeechRecognizer(locale: Locale(identifier: preferred)) { return own }
        return SFSpeechRecognizer.supportedLocales()
            .filter { $0.language.languageCode?.identifier == language }
            .min { $0.identifier < $1.identifier }
            .flatMap(SFSpeechRecognizer.init(locale:))
    }
}

private enum DictationError: Error {
    case noInput
}

/// The microphone through AVAudioEngine, for AudioTap: its tap hands each buffer to the listening's request
@MainActor
private final class EngineInput: AudioInput {
    let engine = AVAudioEngine()
    var request: SFSpeechAudioBufferRecognitionRequest?

    var isRunning: Bool { engine.isRunning }

    func installTap() throws {
        // No input (a simulator without a microphone): installTap would raise an exception Swift can't catch
        guard let request, engine.inputNode.outputFormat(forBus: 0).channelCount > 0 else { throw DictationError.noInput }
        Dictation.tap(engine.inputNode, into: request)
    }

    func removeTap() {
        engine.inputNode.removeTap(onBus: 0)
    }

    func start() throws {
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.stop()
    }
}
