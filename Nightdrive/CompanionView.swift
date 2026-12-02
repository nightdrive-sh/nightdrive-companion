import SwiftUI

/// The app once it knows the computer: Companion's page, and over it, when the computer can't be reached, why, with
/// Try again and Change computer; and while the computer listens through this device, the shell's own banner (#3173).
/// `change` opens the computers and the Hub (PlacesView): from the can't-reach screen, and from the page (bridge 3).
struct CompanionView: View {
    let machine: URL
    let change: () -> Void

    @State private var failure: String?
    @State private var attempt = 0
    @State private var remote = RemoteMicrophone()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            CompanionWebView(machine: machine, attempt: attempt, remote: remote, failed: { failure = $0 },
                             settings: change)
                .ignoresSafeArea()
                .id(machine)
            if remote.listening {
                MicrophoneBanner(host: machine.host?.split(separator: ".").first.map(String.init) ?? "the computer")
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let failure {
                UnreachableView(machine: machine, reason: failure, retry: { attempt += 1 }, change: change)
            }
        }
        .animation(.easeOut(duration: 0.2), value: remote.listening)
        // Back from the background with the error showing (Tailscale was off): try again by itself
        .onChange(of: phase) { _, now in
            if now == .active && failure != nil { attempt += 1 }
        }
    }
}

private struct UnreachableView: View {
    let machine: URL
    let reason: String
    let retry: () -> Void
    let change: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text("Can't reach \(machine.host ?? "the computer")")
                .font(.inter(TypeSize.display, .semibold, relativeTo: .title2))
                .multilineTextAlignment(.center)
            Text(reason)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button("Change computer", action: change)
                    .buttonStyle(.bordered)
                Button("Try again", action: retry)
                    .buttonStyle(.borderedProminent)
                    .tint(Palette.accent)
            }
            .padding(.top, 8)
        }
        .font(.inter(TypeSize.text))
        .padding(32)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
    }
}
