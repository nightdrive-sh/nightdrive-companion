import CoreGraphics
import Foundation
import Observation
@preconcurrency import RoyalVNCKit

/// The computer's screen over VNC (Nightdrive #4363): asks the computer to share a screen (DesktopAPI), connects to it
/// with RoyalVNCKit and hands its pictures to DesktopScreen, which sends the pointer and the keys back through here.
/// Closing ends the share on the computer too, so wayvnc doesn't wait for its idle timeout.
///
/// RoyalVNCKit calls its delegate from its own queues: each call comes over to the main actor, and the pictures are
/// taken at most once a frame however many updates come meanwhile.
@MainActor @Observable
final class DesktopConnection {
    enum Phase: Equatable {
        case idle
        case starting               // asking the computer to share
        case connecting             // the VNC connection opening, signing in
        case connected
        case failed(String)         // why, in words
    }

    private(set) var phase: Phase = .idle
    private(set) var share: DesktopAPI.Share?
    /// The remote screen's size in its pixels, once known
    private(set) var size: CGSize = .zero
    /// The picture, each time it changes (DesktopScreen sets it; outside SwiftUI, which needn't redraw for frames)
    @ObservationIgnored var frame: ((CGImage) -> Void)?
    @ObservationIgnored private(set) var image: CGImage?

    let machine: URL
    private let api: DesktopAPI
    @ObservationIgnored private var connection: VNCConnection?
    @ObservationIgnored private var bridge: Bridge?
    @ObservationIgnored private var redrawPending = false
    @ObservationIgnored private var attempts = ShareAttempts()

    init(machine: URL) {
        self.machine = machine
        api = DesktopAPI(machine: machine)
    }

    var computerName: String { Places.name(machine) }

    /// What the last open asked for, for Try again and the app back in front (extend asks for a new screen each time:
    /// the computer removed the last one when its share stopped)
    private(set) var request: DesktopStart?

    /// Asks the computer to share (mirror: one of its screens, extend: a new one this size) and connects to it. A share
    /// already open is left first.
    func open(_ start: DesktopStart) async {
        let mine = attempts.start()
        request = start
        drop()
        phase = .starting
        // The answer is waited for in the background too: a close as the app goes there must still stop its share
        let done = BackgroundTime.begin("Desktop's start")
        defer { done() }
        do {
            let share = try await api.start(start)
            switch attempts.made(mine) {
            case .use:
                self.share = share
                connect(share)
            case .stop:
                // Closed while it started, and the close's stop may have come first: this share is no one's (#4780)
                stopShare()
            case .ignore:
                break
            }
        } catch {
            guard attempts.failed(mine) else { return }
            phase = .failed(Self.words(for: error, computer: computerName))
        }
    }

    /// Ends the view and the computer's share
    func close() {
        attempts.close()
        let shared = connection != nil || phase == .starting
        drop()
        phase = .idle
        if shared { stopShare() }
    }

    /// The computer's share ended, though the app is going to the background (DesktopView closes it then)
    private func stopShare() {
        BackgroundTime.run("Desktop's stop") { [api] in await api.stop() }
    }

    private func connect(_ share: DesktopAPI.Share) {
        phase = .connecting
        let settings = VNCConnection.Settings(
            isDebugLoggingEnabled: false, hostname: share.host, port: share.port,
            isShared: true,                     // the computer's own screen: its user may be watching too
            isScalingEnabled: false, useDisplayLink: false,
            inputMode: .forwardKeyboardShortcutsEvenIfInUseLocally,
            isClipboardRedirectionEnabled: false, colorDepth: .depth24Bit, frameEncodings: .default)
        let connection = VNCConnection(settings: settings)
        let bridge = Bridge(owner: self, credentials: share)
        connection.delegate = bridge
        self.connection = connection
        self.bridge = bridge
        connection.connect()
    }

    /// Lets the VNC connection go, without telling the computer
    private func drop() {
        connection?.delegate = nil
        connection?.disconnect()
        connection = nil
        bridge = nil
        image = nil
        size = .zero
    }

    // MARK: From RoyalVNCKit, on the main actor

    fileprivate func stateChanged(_ status: VNCConnection.Status, error: Error?, from c: VNCConnection) {
        guard c === connection else { return }
        switch status {
        case .connected: phase = .connected
        case .connecting: phase = .connecting
        case .disconnected, .disconnecting:
            guard status == .disconnected else { return }
            connection = nil
            bridge = nil
            if let error, (error as? VNCError)?.shouldDisplayToUser != false {
                phase = .failed(Self.words(for: error, computer: computerName))
            } else {
                phase = .failed("\(computerName) ended the screen's sharing.")
            }
        @unknown default: break
        }
    }

    fileprivate func framebufferChanged(_ fb: VNCFramebuffer, from c: VNCConnection) {
        guard c === connection else { return }
        size = fb.cgSize
        redraw(fb)
    }

    /// One picture per main-queue turn, however many regions came meanwhile
    fileprivate func redraw(_ fb: VNCFramebuffer) {
        guard !redrawPending else { return }
        redrawPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            redrawPending = false
            guard connection?.framebuffer === fb, let picture = fb.cgImage else { return }
            image = picture
            frame?(picture)
        }
    }

    // MARK: Input, in the remote screen's pixels

    func move(to p: CGPoint) {
        guard let (x, y) = clamp(p) else { return }
        connection?.mouseMove(x: x, y: y)
    }

    func press(_ button: VNCMouseButton, at p: CGPoint) {
        guard let (x, y) = clamp(p) else { return }
        connection?.mouseButtonDown(button, x: x, y: y)
    }

    func release(_ button: VNCMouseButton, at p: CGPoint) {
        guard let (x, y) = clamp(p) else { return }
        connection?.mouseButtonUp(button, x: x, y: y)
    }

    func click(_ button: VNCMouseButton, at p: CGPoint) {
        move(to: p)
        press(button, at: p)
        release(button, at: p)
    }

    func scroll(_ wheel: VNCMouseWheel, at p: CGPoint, steps: Int) {
        guard steps > 0, let (x, y) = clamp(p) else { return }
        connection?.mouseWheel(wheel, x: x, y: y, steps: UInt32(steps))
    }

    /// An X11 keysym down or up (DesktopKeys has the names)
    func key(_ keysym: UInt32, down: Bool) {
        if down { connection?.keyDown(VNCKeyCode(keysym)) } else { connection?.keyUp(VNCKeyCode(keysym)) }
    }

    private func clamp(_ p: CGPoint) -> (UInt16, UInt16)? {
        guard phase == .connected, size.width > 0, size.height > 0 else { return nil }
        let x = min(max(p.x, 0), size.width - 1), y = min(max(p.y, 0), size.height - 1)
        return (UInt16(x), UInt16(y))
    }

    static func words(for error: Error, computer: String) -> String {
        switch error {
        case DesktopAPI.Failure.off: return "\(computer) isn't on, or can't be reached."
        case DesktopAPI.Failure.refused(let why): return why
        case DesktopAPI.Failure.old: return "\(computer)'s Nightdrive can't share its screen yet: update it."
        case DesktopAPI.Failure.noExtend:
            return "Update Nightdrive on \(computer) to extend its desktop to this screen. Mirror shows its own screens."
        case let e as VNCError where e.isAuthenticationError:
            return "\(computer) didn't take the screen's one-time password. Try again."
        case let e as VNCError: return "The screen's connection failed: \(e.localizedDescription)"
        default: return error.localizedDescription
        }
    }
}

/// RoyalVNCKit's delegate: its calls, from its own queues, taken over to the main actor
private final class Bridge: NSObject, VNCConnectionDelegate, @unchecked Sendable {
    weak var owner: DesktopConnection?
    let username: String
    let password: String

    @MainActor init(owner: DesktopConnection, credentials: DesktopAPI.Share) {
        self.owner = owner
        username = credentials.username
        password = credentials.password
    }

    private func main(_ work: @escaping @MainActor (DesktopConnection) -> Void) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                if let owner = self?.owner { work(owner) }
            }
        }
    }

    func connection(_ connection: VNCConnection, stateDidChange connectionState: VNCConnection.ConnectionState) {
        let status = connectionState.status, error = connectionState.error
        nonisolated(unsafe) let c = connection
        main { $0.stateChanged(status, error: error, from: c) }
    }

    /// The share's one-time password; wayvnc's Apple Diffie-Hellman (relax_encryption) wants its user too
    func connection(_ connection: VNCConnection, credentialFor authenticationType: VNCAuthenticationType,
                    completion: @escaping (VNCCredential?) -> Void) {
        if authenticationType.requiresUsername {
            completion(VNCUsernamePasswordCredential(username: username, password: password))
        } else {
            completion(VNCPasswordCredential(password: password))
        }
    }

    func connection(_ connection: VNCConnection, didCreateFramebuffer framebuffer: VNCFramebuffer) {
        nonisolated(unsafe) let c = connection, fb = framebuffer
        main { $0.framebufferChanged(fb, from: c) }
    }

    func connection(_ connection: VNCConnection, didResizeFramebuffer framebuffer: VNCFramebuffer) {
        nonisolated(unsafe) let c = connection, fb = framebuffer
        main { $0.framebufferChanged(fb, from: c) }
    }

    func connection(_ connection: VNCConnection, didUpdateFramebuffer framebuffer: VNCFramebuffer,
                    x: UInt16, y: UInt16, width: UInt16, height: UInt16) {
        nonisolated(unsafe) let fb = framebuffer
        main { $0.redraw(fb) }
    }

    func connection(_ connection: VNCConnection, didUpdateCursor cursor: VNCCursor) {}
}
