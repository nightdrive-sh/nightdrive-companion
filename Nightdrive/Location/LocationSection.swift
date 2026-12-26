import SwiftUI
import UIKit

/// The locations' part of PlacesView (Nightdrive #5791): the switch, off until the user turns it on, and each computer's
/// places with where this device is and "Set to where I am now". The places are made on the computer. The user reads
/// "Your locations", as the computer's Settings say Locations (#6010) and "Location" alone is iOS's permission; the
/// code and the API keep "place".
struct LocationSection: View {
    var location: LocationCenter

    var body: some View {
        Section {
            Toggle("Tell when I arrive or leave", isOn: Binding(get: { location.on },
                                                                set: { on in Task { await location.setEnabled(on) } }))
                .tint(Palette.accent)
            if location.missing != nil {
                Button("Allow in Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
            if location.on {
                let computers = location.watcher.state.computers.filter { !$0.answer.places.isEmpty }
                ForEach(computers, id: \.machine) { c in
                    ForEach(c.answer.places, id: \.place) { p in
                        PlaceRow(location: location, machine: c.machine, place: p,
                                 computer: computers.count > 1 ? Places.name(c.machine) : nil)
                    }
                }
                if computers.isEmpty {
                    Text("No locations yet. Add them on the computer: Settings › Network › Locations.").foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Your locations").font(.inter(TypeSize.small, .semibold))
        } footer: {
            Text(footer).font(.inter(TypeSize.small))
        }
    }

    private var footer: String {
        switch location.missing {
        case .location: "iOS has location off for Nightdrive. Choose Always there."
        case .always: "iOS lets Nightdrive see your location only while it is open. Choose Always, so it notices when you come home."
        case .precise: "Turn on Precise Location too: without it iOS can't tell when you arrive."
        case nil: "For reminders like “when I come home”. iOS watches a circle around each location, and your computer "
            + "(or your own Hub, while it is off) hears only that you came or left, never where you are."
        }
    }
}

private struct PlaceRow: View {
    var location: LocationCenter
    let machine: URL
    let place: WatchedPlace
    /// Named when there are more computers than one
    let computer: String?

    @State private var working = false
    @State private var problem: String?
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name).font(.inter(TypeSize.text, .medium))
                if let computer { Text(computer).font(.mono(TypeSize.small)).foregroundStyle(.secondary) }
                Spacer()
                Text(status).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            if working {
                ProgressView()
            } else {
                // Borderless: in a Form a plain button takes taps on the whole row
                Button("Set to where I am now") { if place.centre == nil { setHere() } else { confirming = true } }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Set \(name) to where I am now")
                    .confirmationDialog("Move \(name) to where you are now?", isPresented: $confirming, titleVisibility: .visible) {
                        Button("Move it here", action: setHere)
                    }
            }
            if let problem { Text(problem).foregroundStyle(.red).font(.inter(TypeSize.body)) }
        }
    }

    /// Capitalized as a heading: the computer keeps "home"
    private var name: String { place.place.prefix(1).uppercased() + place.place.dropFirst() }

    private var status: String {
        guard place.centre != nil else { return "Not set" }
        return switch location.watcher.state.here(place) {
        case true?: "You're here"
        case false?: "Away"
        case nil: "Checking"
        }
    }

    private func setHere() {
        working = true
        problem = nil
        Task {
            do {
                try await location.setHere(machine, place.place)
            } catch {
                problem = (error as? PlaceProblem)?.words ?? "That didn't work. Try again."
            }
            working = false
        }
    }
}
