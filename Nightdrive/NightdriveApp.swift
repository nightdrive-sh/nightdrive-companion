import SwiftUI

/// Nightdrive on an iPad or an iPhone: a thin native shell around Companion's page on the computer (Nightdrive's
/// config/companion/web). The views stay on the web; the shell does what a web app can't: the microphone permission
/// kept for good (MicrophonePermission), native dictation, several computers (Places), and the Hub's copy of Tasks
/// for when no computer is on (HubService, Nightdrive #4061), the computers' notifications (PushCenter, #4360),
/// and the places it comes to and leaves (LocationCenter, #5791).
@main
struct NightdriveApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var places = Places()
    @State private var showPlaces = false
    @Environment(\.scenePhase) private var phase
    private let hub = HubService.shared
    private let push = PushCenter.shared
    private let location = LocationCenter.shared

    init() {
        #if DEBUG
        DebugStartProbe.mark("main")
        #endif
        HubService.registerBackground()
        PushCenter.shared.start()
        LocationCenter.shared.start()
        PodcastsAPI.start()
        // The demo's computer, answered from the app (#4996): for URLSession.shared; AppScheme's session lists it too
        URLProtocol.registerClass(DemoProtocol.self)
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let machine = places.current {
                    CompanionView(machine: machine, change: { showPlaces = true },
                                  opening: push.opening?.machine == machine ? push.opening : nil,
                                  opened: { id in if push.opening?.id == id { push.opening = nil } })
                        .sheet(isPresented: $showPlaces) {
                            PlacesView(places: places, hub: hub, push: push, close: { showPlaces = false })
                        }
                } else {
                    PlacesView(places: places, hub: hub, push: push, close: nil)
                }
            }
            .background(Palette.background)
            .tint(Palette.accent)
            .preferredColorScheme(.dark)
            .task {
                push.computers = { [places] in places.computers }
                location.computers = { [places] in places.computers }
                Task { await location.refresh() }     // onChange(of: phase) doesn't fire for the start, as below
                hub.setHub(places.hub)
                // onChange(of: phase) doesn't fire for the phase the app starts in: the live sync would wait for the
                // next time it comes to the front (a cold start with no sync, #3401)
                if phase != .background { hub.enteredForeground() }
                #if DEBUG
                Task { await DebugRecorderProbe.run() }
                Task { await DebugPodcastsProbe.run() }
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
            if now == .active {
                Task { await push.refreshAuthorization() }
                Task { await location.refresh() }
            }
        }
        // A computer added or removed: subscribed there, or its subscription dropped; its places watched, or no more
        .onChange(of: places.computers) {
            Task { await push.sync() }
            Task { await location.refresh() }
        }
        // A tapped notification: its computer shown, over whatever was open (the page then opens the task or session)
        .onChange(of: push.opening) { _, now in
            guard let now else { return }
            guard places.computers.contains(now.machine) else { return push.opening = nil }
            places.choose(now.machine)
            showPlaces = false
        }
    }
}

/// Colours the shell shows before the page has its own (the page's theme-color and background, web/index.html)
enum Palette {
    static let background = Color(red: 0x0b / 255, green: 0x0b / 255, blue: 0x0d / 255)
    static let backgroundUI = UIColor(red: 0x0b / 255, green: 0x0b / 255, blue: 0x0d / 255, alpha: 1)
    static let accent = Color(red: 0xc0 / 255, green: 0x74 / 255, blue: 0xec / 255)
}
