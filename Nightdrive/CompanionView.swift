import SwiftUI

/// The app once it knows the computer: Companion's page, and over it, when the computer can't be reached, why, with
/// Try again and Change computer; and while the computer listens through this device, the shell's own banner (#3173).
/// `change` opens the computers and the Hub (PlacesView): from the can't-reach screen, and from the page (bridge 3).
///
/// The page opens from the app's copy (Nightdrive #4071): at once when there is one, the computer on or off (its
/// parts on the page then dim and say so), and it is brought up to date meanwhile; the first time, once the copy has
/// come. Only with no copy and no computer is there nothing to show but why. A Nightdrive before #4071 has no copy to
/// give: its page is opened from the computer, as before.
///
/// Until the page has drawn its first frame, StartCover shows the launch screen's picture over it (#4392): the start
/// goes from the launch screen to the page with no blank frame, and a spinner shows only when it is slow.
struct CompanionView: View {
    let machine: URL
    let change: () -> Void
    /// A tapped notification for this computer: its page opens the task or session once loaded (PushCenter)
    var opening: PushOpening?
    var opened: (UUID) -> Void = { _ in }

    @State private var link: ComputerLink?
    @State private var scheme: AppScheme?
    @State private var start: URL?
    @State private var failure: String?
    @State private var attempt = 0
    @State private var remote = RemoteMicrophone()
    @State private var desktop = false
    /// The page has drawn its first frame: the start's cover is gone
    @State private var shown = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            if let start, let scheme {
                CompanionWebView(start: start, machine: machine, scheme: scheme, attempt: attempt, remote: remote,
                                 failed: { failure = $0 }, settings: change, desktop: { desktop = true },
                                 opening: opening, opened: opened, painted: pageShown)
                    .ignoresSafeArea()
                    .id(start)
            }
            if !shown && failure == nil {
                StartCover()
                    .transition(.opacity)
            }
            #if DEBUG
            if DebugStartProbe.on { DebugStartLabel() }
            #endif
            if remote.listening {
                MicrophoneBanner(host: machine.host?.split(separator: ".").first.map(String.init) ?? "the computer")
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let failure {
                UnreachableView(machine: machine, reason: failure, retry: retry, change: change)
            }
        }
        .animation(.easeOut(duration: 0.2), value: remote.listening)
        .animation(.easeOut(duration: 0.15), value: shown)
        // The computer's screen, over the page (#4363)
        .fullScreenCover(isPresented: $desktop) {
            DesktopView(machine: machine, close: { desktop = false })
        }
        .task(id: machine) {
            #if DEBUG
            DebugStartProbe.mark("shell")
            // tools/desktop-sim.sh can open it at the start, without the page (-desktop YES)
            if UserDefaults.standard.bool(forKey: "desktop") { desktop = true }
            #endif
            await open()
        }
        // Back in front: the error showing (Tailscale was off) tries again; otherwise a look at the computer, which
        // brings the page's new files (the open page offers to reload)
        .onChange(of: phase) { _, now in
            guard now == .active else { return }
            if failure != nil { retry() } else { Task { await link?.check() } }
        }
    }

    private func open() async {
        let link = ComputerLink(machine: machine)
        self.link = link
        scheme = AppScheme(link: link)
        start = nil
        failure = nil
        shown = false
        if await link.copy.hasCopy {
            start = Machine.appURL(machine)
            await link.check()
            return
        }
        await link.check()
        switch link.state {
        case .on: start = Machine.appURL(machine)
        case .old: start = machine
        case .off(let why): failure = why
        case .unknown: break
        }
    }

    private func pageShown() {
        guard !shown else { return }
        shown = true
        #if DEBUG
        DebugStartProbe.mark("shown")
        #endif
    }

    private func retry() {
        if start != nil {
            failure = nil
            attempt += 1
        } else {
            Task { await open() }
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
