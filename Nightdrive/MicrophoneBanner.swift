import SwiftUI

/// Over the page while the computer listens through this device (RemoteMicrophone): the microphone opened without a
/// touch here, so the shell says so itself, where the page can't cover it. It takes no touches: the page under it stays
/// usable, and the computer's key ends it.
struct MicrophoneBanner: View {
    let host: String

    @State private var pulse = false

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Color.red)
                .frame(width: 10, height: 10)
                .opacity(pulse ? 0.35 : 1)
                .animation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: pulse)
            Image(systemName: "mic.fill")
            Text("Listening for \(host)")
                .font(.inter(TypeSize.text, .semibold, relativeTo: .subheadline))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Capsule().fill(Color.black.opacity(0.85)))
        .overlay(Capsule().stroke(Palette.accent, lineWidth: 1.5))
        .shadow(radius: 8)
        .padding(.top, 8)
        .frame(maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("The microphone is on: listening for \(host)")
        .onAppear { pulse = true }
    }
}
