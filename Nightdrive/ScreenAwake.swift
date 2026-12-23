import UIKit

/// Whether iOS may turn the screen off by itself: the one place that sets the app's idle timer, as two ask for it apart
/// from each other and one letting go mustn't let go for the other.
/// - `page`: the page's `awake(on)` (bridge 7, Nightdrive #5731), Studio's Control while it has a song: the hands are on
///   the MIDI keyboard, not on the screen. On battery too, as the page is on the screen because it is in use.
/// - `microphone`: RemoteMicrophone's, which has its own rule about charging.
@MainActor
enum ScreenAwake {
    static var page = false { didSet { apply() } }
    static var microphone = false { didSet { apply() } }

    private static func apply() {
        UIApplication.shared.isIdleTimerDisabled = page || microphone
    }
}
