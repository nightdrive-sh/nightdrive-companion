import SwiftUI
import WebKit

/// Companion's page, in a WKWebView that keeps its storage (the page's slots and choices) and lets the page reach the
/// safe area itself (its viewport-fit=cover). It opens `start`: the app's copy (nightdrive://, served by `scheme`,
/// AppScheme), or the computer itself when its Nightdrive has no copy to give. A new `attempt` loads it again.
struct CompanionWebView: UIViewRepresentable {
    let start: URL
    let machine: URL
    let scheme: AppScheme
    let attempt: Int
    let remote: RemoteMicrophone
    let failed: (String?) -> Void
    /// The page asks for the app's computers and Hub (`window.nightdrive.settings()`, bridge 3)
    let settings: () -> Void
    /// The page asks for the computer's screen (`window.nightdrive.desktop()`, bridge 5)
    let desktop: () -> Void
    /// A tapped notification's task or session (PushCenter): its event fired in the page once it has loaded
    let opening: PushOpening?
    let opened: (UUID) -> Void
    /// The page's first frame is on screen: the start's cover goes (StartCover, #4392)
    var painted: () -> Void = {}

    @MainActor
    final class Coordinator {
        let navigation: WebNavigation
        let permission: MicrophonePermission
        let speech: SpeechBridge
        let recorder: RecorderBridge
        let podcasts: PodcastsBridge
        let here: HereBridge
        var attempt = 0
        weak var web: WKWebView?
        /// The page has loaded (its modules, and so its listeners, are there)
        var loaded = false
        var opening: PushOpening?
        var opened: (UUID) -> Void = { _ in }
        var painted: () -> Void = {}
        private var done: UUID?
        private var drawn = false

        /// The page's first frame: two animation frames after its first load finished (its modules have drawn the home
        /// by then, from the copy and the page's kept state), or a moment after it in any case
        func firstFrame() {
            guard !drawn, let web else { return }
            drawn = true
            web.callAsyncJavaScript("await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)))",
                                    arguments: [:], in: nil, in: .page) { [weak self] _ in self?.painted() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.painted() }
        }

        /// The opening's event, once: now if the page is there, else when it has loaded
        func open() {
            guard loaded, let opening, opening.id != done, let web else { return }
            done = opening.id
            if let script = opening.script { web.evaluateJavaScript(script, completionHandler: nil) }
            let id = opening.id, opened = opened
            Task { @MainActor in opened(id) }   // not in the middle of SwiftUI's update, which may have called this
        }

        init(start: URL, machine: URL, remote: RemoteMicrophone, failed: @escaping (String?) -> Void,
             settings: @escaping () -> Void) {
            navigation = WebNavigation(machine: machine, start: start, failed: failed)
            permission = MicrophonePermission(machine: machine)
            speech = SpeechBridge(machine: machine, remote: remote, settings: settings)
            recorder = RecorderBridge(machine: machine)
            podcasts = PodcastsBridge(machine: machine)
            here = HereBridge(machine: machine)
            navigation.finished = { [weak self] in
                self?.loaded = true
                self?.open()
                self?.firstFrame()
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(start: start, machine: machine, remote: remote, failed: failed, settings: settings)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        // The page's own address in the app: its files from the copy, its requests on to the computer
        config.setURLSchemeHandler(scheme, forURLScheme: AppScheme.scheme)
        // Native dictation for the page's hold-to-talk buttons (web/speech.js takes it over the browser's own)
        context.coordinator.speech.desktop = desktop
        context.coordinator.speech.install(in: config)
        // The app's recorder for the Recorder view (bridge 6, #5511)
        context.coordinator.recorder.install(in: config)
        // The app's player for the Podcasts view (bridge 8, #5741)
        context.coordinator.podcasts.install(in: config)
        // Where the device is, for the Maps view at a press of its button (bridge 9, #6022)
        context.coordinator.here.install(in: config)
        // The app has iOS's leave for the location; the page gets it from that bridge only, never from the web view itself
        config.userContentController.addUserScript(
            WKUserScript(source: NoGeolocation.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        #if DEBUG
        DebugProbe.install(in: config)
        DebugStartProbe.install(in: config)
        DebugAwakeProbe.install(in: config)
        DebugTopProbe.install(in: config)
        #endif

        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator.navigation
        web.uiDelegate = context.coordinator.permission
        // The page draws under the status bar and home indicator and pads itself (env(safe-area-inset-*))
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.bounces = false
        // A tap on the status bar scrolls what is in view to its start (Nightdrive #5971)
        _ = TopTap(under: web)
        web.isOpaque = false
        web.backgroundColor = Palette.backgroundUI
        web.scrollView.backgroundColor = Palette.backgroundUI
        // In a web view navigator.standalone is false, so the page leaves the left edge to the browser's gesture, which
        // goes back a step in its history (web/swipe.js, detail.js): this is that gesture
        web.allowsBackForwardNavigationGestures = true
        #if DEBUG
        web.isInspectable = true    // Safari › Develop on the Mac
        DebugStartProbe.mark("load")
        #endif
        context.coordinator.painted = painted
        web.load(URLRequest(url: start))
        context.coordinator.web = web
        return web
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        // The page goes without a word (another computer picked, the can't-reach screen)
        ScreenAwake.page = false
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.navigation.failed = failed
        context.coordinator.speech.settings = settings
        context.coordinator.speech.desktop = desktop
        if attempt != context.coordinator.attempt {
            context.coordinator.attempt = attempt
            context.coordinator.loaded = false
            web.load(URLRequest(url: start))
        }
        context.coordinator.opened = opened
        context.coordinator.painted = painted
        context.coordinator.opening = opening
        context.coordinator.open()
    }
}
