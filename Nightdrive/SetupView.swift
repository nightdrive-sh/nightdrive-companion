import SwiftUI

/// First launch (or Change computer): the computer's Companion address, typed or pasted. Settings › Companion on the
/// computer shows it, `nightdrive companion url` prints it. Pairing by QR replaces this later.
struct SetupView: View {
    let done: (URL) -> Void
    var current: URL?

    @State private var text = ""
    @State private var problem: Machine.Problem?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Nightdrive")
                .font(.inter(TypeSize.title, .semibold, relativeTo: .largeTitle))
            Text("Your computer's Companion address. On the computer: Settings › Companion shows it, or run \(Text("nightdrive companion url").font(.mono(TypeSize.body))).")
                .foregroundStyle(.secondary)

            TextField("https://computer.tailnet.ts.net:8443", text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .textContentType(.URL)
                .font(.mono(TypeSize.text))     // an address, typed as is
                .submitLabel(.go)
                .focused($focused)
                .onSubmit(open)
                .padding(12)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

            if let problem {
                Text(problem.message).foregroundStyle(.red).font(.inter(TypeSize.body, relativeTo: .callout))
            }

            HStack(spacing: 12) {
                // PasteButton reads the clipboard without iOS's "Allow Paste" question
                PasteButton(payloadType: String.self) { strings in
                    guard let first = strings.first else { return }
                    Task { @MainActor in
                        text = first
                        open()
                    }
                }
                .buttonBorderShape(.capsule)
                Spacer()
                Button("Open", action: open)
                    .buttonStyle(.borderedProminent)
                    .tint(Palette.accent)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            Text("Tailscale must be on, on this device and on the computer, logged in as the same user.")
                .font(.inter(TypeSize.small, relativeTo: .footnote))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .font(.inter(TypeSize.text))     // what has no font of its own: the text, the buttons
        .padding(24)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            text = current?.absoluteString ?? ""
            focused = current == nil
        }
    }

    private func open() {
        switch Machine.address(from: text) {
        case .success(let url):
            problem = nil
            done(url)
        case .failure(let p):
            problem = p
        }
    }
}
