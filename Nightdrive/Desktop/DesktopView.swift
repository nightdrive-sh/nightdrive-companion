import SwiftUI

/// Desktop (Nightdrive #4363): the computer's own screen over the page, opened from the home's Desktop card
/// (`window.nightdrive.desktop()`, bridge 5). A bar on top closes it, picks which of the computer's screens to show
/// when it has several, and brings up the on-screen keyboard; the rest is the screen (DesktopScreen). The share ends
/// when it closes and when the app goes to the back, and opens again when the app is back in front.
/// With the computer off or away, the view says so with Try again, as the page's own parts dim then.
struct DesktopView: View {
    let machine: URL
    let close: () -> Void

    @State private var connection: DesktopConnection
    @State private var softKeyboard = false
    @State private var paused = false
    @Environment(\.scenePhase) private var phase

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
        }
        .background(Palette.background.ignoresSafeArea())
        .font(.inter(TypeSize.text))
        .task { await connection.open() }
        .onDisappear { connection.close() }
        // In the back the screen isn't watched: the share ends, and comes again when the app is back
        .onChange(of: phase) { _, now in
            if now == .background, connection.phase != .idle {
                paused = true
                connection.close()
            } else if now == .active, paused {
                paused = false
                Task { await connection.open(output: connection.share?.output) }
            }
        }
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
            if let share = connection.share, share.outputs.count > 1 {
                Menu {
                    Picker("Screen", selection: Binding(
                        get: { share.output },
                        set: { name in Task { await connection.open(output: name) } })) {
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
                    Button("Try again") { Task { await connection.open(output: connection.share?.output) } }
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
