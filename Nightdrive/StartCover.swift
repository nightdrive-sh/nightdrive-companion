import SwiftUI

/// What shows from the launch until the page has drawn its first frame (Nightdrive #4392): the launch screen's own
/// picture (Info.plist's UILaunchScreen: LaunchBackground with LaunchMark in the middle of the whole screen), so a start
/// goes from it to the page with no blank frame between; a small spinner under the mark only when the page is slow.
/// Before #4392 the launch screen was iOS's plain one (white in light mode) and the page's place the bare background,
/// for as long as the page's first load waited for the computer (up to its 6 s timeout when it was out of reach).
struct StartCover: View {
    /// The page opens from the app's copy within ~0.5 s (the simulator's cold start): past this, something is slow
    static let spinnerAfter: Duration = .milliseconds(1200)

    @State private var slow = false

    var body: some View {
        ZStack {
            Palette.background
            Image("LaunchMark")
            if slow {
                ProgressView()
                    .tint(Color(white: 0.6))
                    .offset(y: 64)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .animation(.easeIn(duration: 0.3), value: slow)
        .task {
            try? await Task.sleep(for: Self.spinnerAfter)
            slow = true
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Opening")
        .accessibilityIdentifier("start-cover")
    }
}
