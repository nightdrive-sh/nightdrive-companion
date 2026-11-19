import Observation
import UIKit

/// The app as the computer's microphone (Dashboard #3173; Nightdrive's protocol.md › The microphone). With the
/// computer's lid closed, its dictation key asks the page to listen; the page does it through SpeechBridge with
/// `remote` set. This keeps what the shell itself does about it:
/// - `listening`: the computer is listening through this device now. CompanionView shows MicrophoneBanner over the page
///   then, which the page can't hide, as the microphone opened without a touch here.
/// - `wanted`: the computer wants this device as its microphone (the page says so from the state). While it does and
///   the device is charging, the screen stays on: if iOS locked it, the app would go to the background and stop
///   hearing. On battery iOS locks it as usual.
@MainActor
@Observable
final class RemoteMicrophone {
    private(set) var listening = false
    private var listeningId = 0

    var wanted = false {
        didSet { keepAwake() }
    }

    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let center = NotificationCenter.default
        for name in [UIDevice.batteryStateDidChangeNotification, UIApplication.didBecomeActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.keepAwake() }
            })
        }
    }

    /// The page's listening `id` started for the computer
    func started(_ id: Int) {
        listeningId = id
        listening = true
    }

    /// A listening ended: the banner goes only with the computer's own
    func ended(_ id: Int) {
        guard id == listeningId else { return }
        listening = false
    }

    private func keepAwake() {
        let state = UIDevice.current.batteryState
        let charging = state == .charging || state == .full
        UIApplication.shared.isIdleTimerDisabled = wanted && charging
    }
}
