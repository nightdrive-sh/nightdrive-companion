import SwiftUI
import UIKit

/// The notifications' part of PlacesView (Nightdrive #4360): one switch for all the computers. On asks iOS the first
/// time and subscribes on each computer (PushCenter); off deletes the relay addresses and unsubscribes. A computer
/// sends only Nightdrive's own (a Tasks run's question or report, Claude, Remind), only while nobody is at it.
struct NotificationsSection: View {
    var push: PushCenter

    var body: some View {
        Section {
            Toggle("Notifications", isOn: Binding(get: { push.enabled && push.authorization == .authorized },
                                                  set: { on in Task { await push.setEnabled(on) } }))
                .tint(Palette.accent)
            if push.authorization == .denied {
                Button("Allow in Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            }
        } header: {
            Text("Notifications").font(.inter(TypeSize.small, .semibold))
        } footer: {
            Text(push.authorization == .denied
                 ? "iOS has notifications off for Nightdrive."
                 : "A run's question, a report ready, Claude and reminders from your computers, while you're away from them.")
                .font(.inter(TypeSize.small))
        }
    }
}
