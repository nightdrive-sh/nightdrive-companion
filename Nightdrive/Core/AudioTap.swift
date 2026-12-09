import Foundation

/// The microphone's input as Dictation uses it: AVAudioEngine's input node and its tap (Dictation's EngineInput), or a
/// stand-in in the tests.
@MainActor
protocol AudioInput: AnyObject {
    var isRunning: Bool { get }
    /// Puts the tap on the input; throws when there is no input to tap (a simulator without a microphone)
    func installTap() throws
    func removeTap()
    func start() throws
    func stop()
}

/// One tap on the microphone at a time (#4780). AVAudioEngine raises an exception Swift can't catch when a tap is put
/// on a bus that has one already (`nullptr == Tap()`): the app crashed on the next dictation after a start that failed
/// (a call, another app holding the microphone) or an engine that stopped by itself (AirPods put on or taken off), as
/// the tap was only taken off a running engine. So the tap is taken off whenever this put it on, running or not, and
/// a start first clears whatever the last listening left.
@MainActor
final class AudioTap {
    private let input: any AudioInput
    private(set) var tapped = false

    init(_ input: any AudioInput) {
        self.input = input
    }

    var isRunning: Bool { input.isRunning }

    /// The tap on, the input running; on a failure nothing is left on
    func start() throws {
        stop()
        try input.installTap()
        tapped = true
        do {
            try input.start()
        } catch {
            stop()
            throw error
        }
    }

    /// The input stopped if it runs, and the tap off if it is on
    func stop() {
        if input.isRunning { input.stop() }
        if tapped {
            input.removeTap()
            tapped = false
        }
    }
}
