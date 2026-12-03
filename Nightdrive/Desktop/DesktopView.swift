import SwiftUI

/// Desktop (Nightdrive #4363): the computer's own screen over the page, opened from the home's Desktop card
/// (`window.nightdrive.desktop()`, bridge 5). A bar on top closes it, picks which of the computer's screens to show
/// when it has several, and brings up the on-screen keyboard; the rest is the screen (DesktopScreen). The share ends
/// when it closes and when the app goes to the back, and opens again when the app is back in front.
/// With the computer off or away, the view says so with Try again, as the page's own parts dim then.
/// Mirror | Extend (#4396, #4364's contract): Mirror shows one of the computer's screens, Extend has the computer make a
/// new screen of this view's size and shows that one, so the device is a display beside its own. The last pick is kept
/// for the next time; Extend's size is taken when it starts (turning the device isn't followed).
struct DesktopView: View {
    let machine: URL
    let close: () -> Void

    @State private var connection: DesktopConnection
    @State private var softKeyboard = false
    @State private var paused = false
    @State private var mode = DesktopMode.remembered()
    /// The screen's area in points, below the bar: Extend's size
    @State private var area: CGSize = .zero
    @Environment(\.scenePhase) private var phase
    @Environment(\.displayScale) private var scale

    init(machine: URL, close: @escaping () -> Void) {
        self.machine = machine
        self.close = close
        _connection = State(initialValue: DesktopConnection(machine: machine))
    }

    var body: some View {
        VStack(spacing: 0) {
            bar
            ZStack {
                Color.black
                if connection.phase == .connected || connection.image != nil {
                    DesktopScreen(connection: connection, softKeyboard: softKeyboard,
                                  softKeyboardChanged: { softKeyboard = $0 })
                        .opacity(connection.phase == .connected ? 1 : 0.35)
                }
                status
            }
            .ignoresSafeArea(.container, edges: [.bottom, .horizontal])
            // The whole area the picture may fill, the edges it reaches past the safe area included
            .onGeometryChange(for: CGSize.self) { g in
                CGSize(width: g.size.width + g.safeAreaInsets.leading + g.safeAreaInsets.trailing,
                       height: g.size.height + g.safeAreaInsets.bottom)
            } action: { size in
                area = size
                // The first share waits for the size, which Extend asks for
                if connection.request == nil, size.width > 0, size.height > 0 { open() }
            }
        }
        .background(Palette.background.ignoresSafeArea())
        .font(.inter(TypeSize.text))
        .onDisappear { connection.close() }
        // In the back the screen isn't watched: the share ends, and comes again when the app is back
        .onChange(of: phase) { _, now in
            if now == .background, connection.phase != .idle {
                paused = true
                connection.close()
            } else if now == .active, paused {
                paused = false
                again()
            }
        }
    }

    /// A new share as the mode says: mirror the screen shown last (when it was mirrored), extend at the view's size
    private func open(output: String? = nil) {
        let start: DesktopStart = mode == .extend ? .extend(points: area, scale: scale) : .mirror(output: output)
        Task { await connection.open(start) }
    }

    /// The same as the last time: Try again, and the app back in front
    private func again() {
        open(output: connection.request?.mode == .mirror ? connection.share?.output : nil)
    }

    private func pick(_ new: DesktopMode) {
        guard new != mode else { return }
        mode = new
        new.remember()
        open()
    }

    private var bar: some View {
        HStack(spacing: 14) {
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 17, weight: .semibold))
            }
            .accessibilityLabel("Close the desktop")
            .accessibilityIdentifier("desktop.close")
            Text(connection.computerName)
                .font(.inter(TypeSize.text, .semibold))
                .lineLimit(1)
            Spacer()
            Picker("Mode", selection: Binding(get: { mode }, set: pick)) {
                Text("Mirror").tag(DesktopMode.mirror).accessibilityIdentifier("desktop.mode.mirror")
                Text("Extend").tag(DesktopMode.extend).accessibilityIdentifier("desktop.mode.extend")
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .accessibilityIdentifier("desktop.mode")
            if mode == .mirror, connection.request?.mode == .mirror, let share = connection.share,
               share.outputs.count > 1 {
                Menu {
                    Picker("Screen", selection: Binding(
                        get: { share.output },
                        set: { name in open(output: name) })) {
                        ForEach(share.outputs) { Text($0.label).tag($0.name) }
                    }
                } label: {
                    Label(share.outputs.first { $0.name == share.output }?.label ?? share.output,
                          systemImage: "display")
                }
                .accessibilityIdentifier("desktop.output")
            }
            Button { softKeyboard.toggle() } label: {
                Image(systemName: softKeyboard ? "keyboard.chevron.compact.down" : "keyboard")
                    .font(.system(size: 17, weight: .regular))
            }
            .disabled(connection.phase != .connected)
            .accessibilityLabel(softKeyboard ? "Hide keyboard" : "Keyboard")
            .accessibilityIdentifier("desktop.keyboard")
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
        .foregroundStyle(.primary)
    }

    @ViewBuilder private var status: some View {
        switch connection.phase {
        case .idle, .starting, .connecting:
            VStack(spacing: 12) {
                ProgressView()
                Text(connection.phase == .connecting ? "Connecting to the screen…"
                     : mode == .extend ? "Asking \(connection.computerName) for a screen this size…"
                     : "Asking \(connection.computerName) for its screen…")
                    .foregroundStyle(.secondary)
            }
        case .failed(let why):
            VStack(spacing: 16) {
                Image(systemName: "display.trianglebadge.exclamationmark")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(.secondary)
                Text(why)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("desktop.failed")
                HStack(spacing: 12) {
                    Button("Close", action: close).buttonStyle(.bordered)
                    Button("Try again", action: again)
                        .buttonStyle(.borderedProminent)
                        .tint(Palette.accent)
                }
            }
            .padding(32)
            .frame(maxWidth: 520)
        case .connected:
            Color.clear.frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityIdentifier("desktop.connected")
        }
    }
}
