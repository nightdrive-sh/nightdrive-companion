import SwiftUI

/// Nightdrive on an iPad or an iPhone: a thin native shell around Companion's page on the computer (Nightdrive's
/// config/companion/web). The views stay on the web; the shell does only what a web app can't: the microphone permission
/// kept for good (MicrophonePermission), and later native dictation, push, VNC and Face ID.
@main
struct NightdriveApp: App {
    @State private var machine = Machine.saved

    var body: some Scene {
        WindowGroup {
            Group {
                if let machine {
                    CompanionView(machine: machine, change: { self.machine = nil })
                } else {
                    SetupView(done: { url in
                        Machine.saved = url
                        self.machine = url
                    }, current: Machine.saved)
                }
            }
            .background(Palette.background)
            .tint(Palette.accent)
            .preferredColorScheme(.dark)
        }
    }
}

/// Colours the shell shows before the page has its own (the page's theme-color and background, web/index.html)
enum Palette {
    static let background = Color(red: 0x0b / 255, green: 0x0b / 255, blue: 0x0d / 255)
    static let backgroundUI = UIColor(red: 0x0b / 255, green: 0x0b / 255, blue: 0x0d / 255, alpha: 1)
    static let accent = Color(red: 0xc0 / 255, green: 0x74 / 255, blue: 0xec / 255)
}
