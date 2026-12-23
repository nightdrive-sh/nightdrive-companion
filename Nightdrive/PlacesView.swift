import SwiftUI

/// The computers and the Hub: at first launch (no computer yet), from the page (its host name, bridge 3) and from the
/// can't-reach screen. Each computer and the Hub shows whether it answers now; tapping a computer shows its Companion.
/// A computer's address comes from Settings › Companion on it (`nightdrive companion url`), the Hub's from its install.
struct PlacesView: View {
    @Bindable var places: Places
    var hub: HubService
    var push: PushCenter
    /// nil at first launch: the view stays until a computer is added
    var close: (() -> Void)?

    @State private var reach: [URL: Reachability] = [:]
    @State private var adding = ""
    @State private var problem: Machine.Problem?
    @FocusState private var addFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(places.computers, id: \.self) { url in
                        Button { choose(url) } label: { ComputerRow(url: url, current: url == places.current,
                                                                    reach: reach[url] ?? .checking) }
                            .tint(.primary)
                    }
                    .onDelete { rows in rows.map { places.computers[$0] }.forEach(places.remove) }
                    addRow
                } header: {
                    Text("Computers").font(.inter(TypeSize.small, .semibold))
                } footer: {
                    let command = Text("nightdrive companion url").font(.mono(TypeSize.small))
                    // One literal: Text's own interpolation keeps the command's font (a String's + wouldn't)
                    Text("On the computer, Settings › Companion shows its address, or run \(command). Tailscale must be on, here and there, as the same user.")
                        .font(.inter(TypeSize.small))
                }
                if DemoProtocol.snapshot != nil, !places.computers.contains(DemoSnapshot.url) {
                    Section {
                        Button("Try the demo", systemImage: "sparkles") { choose(demo: DemoSnapshot.url) }
                    } footer: {
                        Text("No computer yet? A made-up one, inside the app: its sessions, tasks, notes and music, to look around. Nothing in it is sent anywhere.")
                            .font(.inter(TypeSize.small))
                    }
                }
                HubSection(places: places, hub: hub)
                NotificationsSection(push: push)
                if LocationCenter.available { LocationSection(location: .shared) }
            }
            .font(.inter(TypeSize.text))
            .navigationTitle("Nightdrive")
            .toolbar {
                if let close, places.current != nil {
                    ToolbarItem(placement: .confirmationAction) { Button("Done", action: close) }
                }
            }
            .task(id: places.computers) { await check() }
            .refreshable { await check() }
            .onAppear { addFocused = places.computers.isEmpty }
        }
    }

    private var addRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                TextField("https://computer.tailnet.ts.net:8443", text: $adding)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .submitLabel(.go)
                    .font(.mono(TypeSize.text))
                    .focused($addFocused)
                    .onSubmit(add)
                // PasteButton reads the clipboard without iOS's "Allow Paste" question
                PasteButton(payloadType: String.self) { strings in
                    guard let first = strings.first else { return }
                    Task { @MainActor in
                        adding = first
                        add()
                    }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.capsule)
                Button("Add", action: add)
                    .disabled(adding.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let problem {
                Text(problem.message).foregroundStyle(.red).font(.inter(TypeSize.body))
            }
        }
    }

    private func add() {
        switch Machine.address(from: adding) {
        case .success(let url):
            problem = nil
            adding = ""
            places.add(url)
            close?()
        case .failure(let p):
            problem = p
        }
    }

    /// The demo's computer (DemoProtocol, #4996), added as any computer is: removed the same way
    private func choose(demo url: URL) {
        places.add(url)
        close?()
    }

    private func choose(_ url: URL) {
        places.choose(url)
        close?()
    }

    private func check() async {
        await withTaskGroup(of: (URL, Reachability).self) { group in
            for url in places.computers {
                reach[url] = .checking
                group.addTask { (url, await Reachability.computer(url)) }
            }
            for await (url, r) in group { reach[url] = r }
        }
    }
}

private struct ComputerRow: View {
    let url: URL
    let current: Bool
    let reach: Reachability

    var body: some View {
        HStack(spacing: 12) {
            ReachDot(reach: reach)
            VStack(alignment: .leading, spacing: 2) {
                Text(Places.name(url)).font(.inter(TypeSize.text, .medium))
                Text(DemoSnapshot.isDemo(url) ? "Made up, in the app" : url.host ?? url.absoluteString)
                    .font(.mono(TypeSize.small)).foregroundStyle(.secondary)
            }
            Spacer()
            if current { Image(systemName: "checkmark").foregroundStyle(Palette.accent) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(reach.label)
    }
}

/// Green: answers; red: doesn't; grey while it is asked
struct ReachDot: View {
    let reach: Reachability

    var body: some View {
        Circle()
            .fill(reach == .yes ? Color.green : reach == .checking ? Color.gray : Color.red)
            .frame(width: 9, height: 9)
            .accessibilityHidden(true)
    }
}

extension Reachability {
    var label: String {
        switch self {
        case .checking: "Checking"
        case .yes: "Reachable"
        case .no: "Can't reach it"
        }
    }
}
