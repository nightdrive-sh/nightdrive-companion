import SwiftUI

/// Nightdrive on an iPad or an iPhone: a thin native shell around Companion's page on the computer (Nightdrive's
/// config/companion/web). The views stay on the web; the shell does what a web app can't: the microphone permission
/// kept for good (MicrophonePermission), native dictation, several computers (Places), and the Hub's copy of Tasks
/// for when no computer is on (HubService, Nightdrive #4061).
@main
struct NightdriveApp: App {
    @State private var places = Places()
    @State private var showPlaces = false
    @Environment(\.scenePhase) private var phase
    private let hub = HubService.shared

    init() {
        HubService.registerBackground()
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let machine = places.current {
                    CompanionView(machine: machine, change: { showPlaces = true })
                        .sheet(isPresented: $showPlaces) {
                            PlacesView(places: places, hub: hub, close: { showPlaces = false })
                        }
                } else {
                    PlacesView(places: places, hub: hub, close: nil)
                }
            }
            .background(Palette.background)
            .tint(Palette.accent)
            .preferredColorScheme(.dark)
            .task {
                hub.setHub(places.hub)
                // onChange(of: phase) doesn't fire for the phase the app starts in: the live sync would wait for the
                // next time it comes to the front (a cold start with no sync, #3401)
                if phase != .background { hub.enteredForeground() }
                #if DEBUG
                await DebugHub.run(hub.engine)
                #endif
            }
        }
        .onChange(of: phase) { _, now in
            switch now {
            // Inactive too: open under a system alert (a permission's), the app is on screen and its views need the copy
            case .active, .inactive: hub.enteredForeground()
            case .background: hub.enteredBackground()
            default: break
            }
        }
    }
}

/// Colours the shell shows before the page has its own (the page's theme-color and background, web/index.html)
enum Palette {
    static let background = Color(red: 0x0b / 255, green: 0x0b / 255, blue: 0x0d / 255)
    static let backgroundUI = UIColor(red: 0x0b / 255, green: 0x0b / 255, blue: 0x0d / 255, alpha: 1)
    static let accent = Color(red: 0xc0 / 255, green: 0x74 / 255, blue: 0xec / 255)
}
