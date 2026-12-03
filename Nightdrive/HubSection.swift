import SwiftUI

/// The Hub's part of PlacesView: its address, whether it answers, the last sync and the changes made here that wait
/// for it. The Hub carries Tasks and Notes (then Inbox) between the computers and this device, also while no computer
/// is on (Nightdrive's docs/hub.md); the address is what the Hub's install printed.
struct HubSection: View {
    @Bindable var places: Places
    var hub: HubService

    @State private var text = ""
    @State private var problem: HubAddress.Problem?
    @State private var reach: Reachability = .checking

    var body: some View {
        Section {
            HStack(spacing: 10) {
                if places.hub != nil { ReachDot(reach: reach) }
                TextField("https://hub.tailnet.ts.net:8470", text: $text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .submitLabel(.done)
                    .font(.mono(TypeSize.text))
                    .onSubmit(save)
                if text != (places.hub?.absoluteString ?? "") {
                    Button("Save", action: save)
                }
            }
            if let problem {
                Text(problem.message).foregroundStyle(.red).font(.inter(TypeSize.body))
            }
            if places.hub != nil {
                LabeledContent("Sync", value: syncLine)
                if let why = hub.status.problem, hub.status.reach != .reachable || reach != .yes {
                    Text(why).font(.inter(TypeSize.small)).foregroundStyle(.secondary)
                }
                if hub.status.syncing {
                    // A sync runs: Sync now would only queue another (Nightdrive #4380)
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Syncing…").foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                } else {
                    Button("Sync now") { hub.syncNow() }
                }
            }
        } header: {
            Text("Hub").font(.inter(TypeSize.small, .semibold))
        } footer: {
            Text("The Hub carries Tasks and Notes between your computers and this device, also while no computer is on. "
                 + "Changes made here wait until it answers.")
                .font(.inter(TypeSize.small))
        }
        .onAppear { text = places.hub?.absoluteString ?? "" }
        .task(id: [places.hub?.absoluteString ?? "", hub.status.lastSync?.description ?? ""]) {
            guard let url = places.hub else { return }
            reach = .checking
            reach = await Reachability.hub(url)
        }
    }

    private var syncLine: String {
        let s = hub.status
        var parts: [String] = []
        if s.syncing {
            parts.append(s.total > 0 ? "Syncing… \(s.done)/\(s.total)" : "Syncing…")
        } else {
            switch s.reach {
            case .unreachable: parts.append("Can't reach it")
            case .unknown: parts.append("Not yet")
            default:
                if let t = s.lastSync { parts.append("Synced \(t.formatted(date: .omitted, time: .shortened))") }
            }
        }
        if s.pending > 0 { parts.append("\(s.pending) change\(s.pending == 1 ? "" : "s") waiting") }
        return parts.isEmpty ? "–" : parts.joined(separator: " · ")
    }

    private func save() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            problem = nil
            places.setHub(nil)
            hub.setHub(nil)
            return
        }
        switch HubAddress.parse(trimmed) {
        case .success(let url):
            problem = nil
            text = url.absoluteString
            places.setHub(url)
            hub.setHub(url)
        case .failure(let p):
            problem = p
        }
    }
}
