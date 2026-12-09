import Foundation
import XCTest

@testable import AppCore

/// The microphone's tap (Dictation, #4780): AVAudioEngine raises an exception that ends the app when a tap is put on
/// a bus that has one, so the stand-in fails the test there instead
final class AudioTapTests: XCTestCase {
    @MainActor
    final class Input: AudioInput {
        enum Failure: Error { case busy, noInput }
        var tap = false, isRunning = false
        var startFails = false, noInput = false
        var installs = 0

        func installTap() throws {
            if noInput { throw Failure.noInput }
            XCTAssertFalse(tap, "installTap on a bus with a tap: AVAudioEngine's nullptr == Tap(), the crash")
            tap = true
            installs += 1
        }

        func removeTap() { tap = false }

        func start() throws {
            if startFails { throw Failure.busy }
            isRunning = true
        }

        func stop() { isRunning = false }
    }

    @MainActor
    func testListeningTwice() throws {
        let input = Input(), audio = AudioTap(input)
        try audio.start()
        XCTAssertTrue(input.tap && input.isRunning)
        audio.stop()
        XCTAssertFalse(input.tap || input.isRunning)
        try audio.start()
        XCTAssertEqual(input.installs, 2)
    }

    /// A call or another app holding the microphone: the engine doesn't start, and the next try still can
    @MainActor
    func testAStartThatFailsLeavesNoTap() throws {
        let input = Input(), audio = AudioTap(input)
        input.startFails = true
        XCTAssertThrowsError(try audio.start())
        XCTAssertFalse(input.tap)
        XCTAssertFalse(audio.tapped)
        input.startFails = false
        try audio.start()
        XCTAssertTrue(input.isRunning)
    }

    /// AirPods put on: the engine stops by itself, with its tap still on
    @MainActor
    func testAnEngineThatStoppedByItselfHasItsTapTakenOff() throws {
        let input = Input(), audio = AudioTap(input)
        try audio.start()
        input.isRunning = false
        audio.stop()
        XCTAssertFalse(input.tap)
        try audio.start()
        XCTAssertTrue(input.tap && input.isRunning)
    }

    /// A start over one that was never stopped clears it first
    @MainActor
    func testAStartOverAListeningClearsItFirst() throws {
        let input = Input(), audio = AudioTap(input)
        try audio.start()
        try audio.start()
        XCTAssertEqual(input.installs, 2)
    }

    @MainActor
    func testNoInputPutsNoTap() {
        let input = Input(), audio = AudioTap(input)
        input.noInput = true
        XCTAssertThrowsError(try audio.start())
        XCTAssertFalse(audio.tapped)
        audio.stop()
        XCTAssertFalse(input.isRunning)
    }
}
