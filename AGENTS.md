# Agent notes

Nightdrive's iOS app (iPhone + iPad): a thin Swift shell around Companion's web page on the computer. The views stay in
Nightdrive's repo (`config/companion/web`, its `protocol.md` and `docs/companion.md`): change a view there, not here.
The shell does only what the web can't: the microphone permission, native dictation, the iPad as the computer's
microphone (now), push, VNC (later, Dashboard #3174's roadmap).

**Layout**
- `Nightdrive/`: the app. One file, one thing: `Places` + `Keychain` (the computers,
  the chosen one and the Hub, #4070), `PlacesView` + `HubSection` (their screen), `Reachability`, `CompanionView` (the
  page and the can't-reach screen), `StartCover` (the launch screen's picture over the page until its first frame,
  #4392), `CompanionWebView` (the WKWebView), `TopTap` (a tap on the status bar, told to the page, which scrolls what is in view to its start, Nightdrive #5971), `WebNavigation` (where it may go, errors),
  `MicrophonePermission` (answers the page's microphone request, so it never asks), `ComputerLink` (whether the
  computer answers, when it was last seen), `AppScheme` + `ProxyLoad` (the page's own address `nightdrive://<host>-<port>/`:
  its files from the copy, `/api/…` on to the computer, #4071), `HubAskAPI` (Ask Claude's `/api/ask…` to the Hub's
  Ask Claude while the computer is off, #4422), `Dictation` (native speech
  recognition), `SpeechBridge` + `SpeechBridgeScript` (the page's `window.nightdrive.SpeechRecognition`, protocol.md ›
  The app), `RemoteMicrophone` + `MicrophoneBanner` (the app as the computer's microphone, #3173: protocol.md › The
  microphone), `ScreenAwake` (the idle timer: the page's `awake`, Nightdrive #5731, and the microphone's), `DebugProbe`, `DebugNotesProbe`, `DebugInboxProbe`, `DebugAskProbe`, `DebugStartProbe`, `DebugAwakeProbe`, `DebugTopProbe`, `DebugRecorderProbe`, `DebugPodcastsProbe` and `DebugHub` (debug builds only), `HubService` (the sync's runs: live, background), `BackgroundTime` (work that must finish as the app
  leaves: the sync, the Desktop's stop), `PushCenter`
  (notifications: the permission, the APNs token, taps, and `AppDelegate`) + `NotificationsSection` (its switch),
  `PhoneRecorder` + `RecorderBridge` (the app's own recorder for the page's Recorder view, bridge 6, Nightdrive #5511: AAC, the audio background mode so it records locked; `RecordingFile`: recorded as ADTS, `.recording.aac`, so a recording the app didn't live to save still plays, made an m4a at Save or by the next launch's rescue, #5514), `RecorderAPI` (the page's `/api/recorder…` from the recordings made here, Hub or not) + `RecorderSender` (with no Hub, a recording posted to the computer's `/api/recorder/upload` and its transcript fetched back), `DemoProtocol` (the demo's computer, #4996: "Try the demo" on the computers' screen adds `demo.nightdrive.invalid`,
  whose every request a URLProtocol answers from `Demo/companion-demo.json`, so the copy, AppScheme, ComputerLink and
  push take it as any computer; POSTs get 409 and the page's toast says it's the demo).
- `Nightdrive/Core/`: the shell's own rules, Foundation only and a package for its tests (#4780): `Machine` (a
  computer's address, and whose origin is the computer's page: the microphone, the speech bridge), `NavigationPolicy`
  (where the web view may go: another site only for a tapped link, #5623), `SameOriginRedirects` (a request to the
  computer follows a redirect only on the computer: ProxyLoad, DesktopAPI, RecorderSender), `AudioTap` (one tap on the microphone at a time: a second `installTap` is an exception
  Swift can't catch, the app's end), `DemoSnapshot` (the demo's answers and its times moved to the day it is opened,
  by the rules of Nightdrive's `config/companion/lib/demosnap.py`: change both together).
- `Nightdrive/Hub/`: the Hub sync, Foundation only, so it is also a Swift package for its tests (`Package.swift`,
  `Tests/`): a port of Nightdrive's `config/hub/lib` (client, manifest, sync, fresh, bases, the rules) against the
  Hub's `docs/protocol.md`. Keep its rules the same as the Python's: change both together. `RecorderRules` (`recorder-in`, this device's folder only; `recorder`'s transcripts only) and `RecorderCopy` (the recordings made here, their state on the way) are Recorder's (Nightdrive #5511). `TasksCopy+Undo` takes back an edit of Tasks made here (`/api/tasks/undo` for its own `app-…` ids, kept in memory; the computer's go on to it, #6034). `HubUpload` sends a file over 16 MiB in pieces (protocol.md › Big files, Nightdrive's transfer.py, #5516): a Hub without `uploads` takes up to 64 MiB whole, a bigger file waits (`too_large`). Against a hostile Hub (Nightdrive #5622, as config/hub/lib): a read's body must be its Hub-Hash and the listed change's version and hash (`checkedListed`), an upload's `received` a byte of the file and the end of the piece sent (at most `rewinds` times not), an answer at most `HubClient.maxBody` (64 MiB); each else the Hub's `protocol` error, nothing agreed. WebCopy's page files are capped at their listed size and 16 MiB. The copy is plain files
  under Application Support/Hub (`HubFolder`), and the queue of outgoing changes is the copy against its manifest.
  Keep files ~200–400 lines, plan a new feature in small files from the start.
- `Nightdrive/Desktop/`: the computer's screen (#4363, Nightdrive #3185's contract), opened by the page's Desktop card
  (bridge 5, `desktop()`): `DesktopAPI` (`/api/vnc/start` and `/stop`), `DesktopConnection` (RoyalVNCKit, MIT, pinned
  by revision in the project as it builds with unsafe flags, embedded as a dynamic framework), `DesktopScreen` (the
  picture, touch as the pointer), `DesktopInput` + `DesktopKeys` (the on-screen and hardware keyboards as X11 keysyms),
  `DesktopView` (its bar: Mirror | Extend, the output picker), `Start/DesktopStart` (#4396, #4364's contract: the
  start's body per mode, Extend's size in pixels and scale, the pick kept), `Start/ShareAttempts` (#4780: a share
  started as the view closed is stopped) and `Start/ShareHost` (#5623: the start's host must be the computer's name or
  a Tailscale address, loopback only for a computer on loopback), Foundation only, a package for its tests.
  RoyalVNCKit speaks VNC, Apple Diffie-Hellman and MS-Logon II only, not RSA-AES or VeNCrypt: the computer's wayvnc
  runs with relax_encryption and a user (the tailnet encrypts the link).
- `Nightdrive/Podcasts/`: Podcasts' player and library on the phone (#5741, Nightdrive's protocol.md › Podcasts), with the
  computer off too. The page's view asks `/api/podcasts…`, which `PodcastsAPI` answers here from the Hub's copy (Hub or
  not; the demo's computer excepted), and plays through bridge 8, `window.nightdrive.podcasts` (`PodcastsBridge`).
  `PodcastPlayer` (AVPlayer, the background; what CarPlay builds on), `PodcastLockScreen` (its title, cover and buttons),
  `PodcastDownloads` (iOS's own background session, the files kept by this device), `PodcastCovers`, `PodcastNet` (which
  addresses may be asked: public ones, a local one only for a feed the user added from that network), `PodcastSettings`
  (this device's own). The library's rules are `Hub/Podcasts/`, the same as Nightdrive's `plugins/podcasts/lib`: change
  both together. The phone never writes the Hub's `feeds/` or `fetcher.json`. The place is written as it plays and sent by
  a sync of that collection alone (`HubEngine.sync(only:)`), locked too; one started on another device stops here, which
  is told from the place's own last stamp.
- `Nightdrive/Location/`: the places the device comes to and leaves (#5791, Nightdrive's protocol.md › Places; the user
  reads "Your locations", #6010, as the computer says Locations), off until
  the switch on the computers' screen: `LocationCenter` (iOS's side: the permission, a region per circle, which starts the
  app in the background at a crossing; a position is asked only at a press: "Set to where I am now", and the page's map), `HereBridge` (that map's button, bridge 9, Nightdrive #6022: answered to the page alone, never sent on; the page's side is `Core/HereScript`, and navigator.geolocation stays taken away, `Core/NoGeolocation`), `LocationSection` (the
  switch and the places), and `Rules/`, Foundation only and a package for its tests: `PlaceWatchState` (which side of each
  circle, the crossings nobody has taken yet; a side that changed however it was learnt is a crossing), `PlaceWatcher`
  (sends them to the computer, else the Hub, else keeps them; tells what is watched), `PlaceComputer` (the requests).
  `Hub/PlacesOnHub` writes `places/HOST/DEVICE.json`, straight to the Hub as RemindAnswer; the Hub's
  services tell reminders and run rules by it with the computer off (#5736). The state is in the Keychain,
  this device only: a backup on another phone would else speak as this one. Never log or keep a position.
- `Nightdrive/Web/`: the app's copy of Companion's page (#4071), Foundation only and a package of its own for its tests
  like Hub/: `WebManifest` (Nightdrive's `GET /api/app/manifest`, `config/companion/lib/webfiles.py`), `WebCopy` (the
  copy, synced whole or not at all), `WebAPI` (what the page may send on: any `/api/…` path, GET/HEAD/POST). Contract:
  Nightdrive's protocol.md › The app's copy.
- `Push/`: the computers' notifications (#4360, Nightdrive #2894's note › Contract details), Foundation only, compiled
  into the app and into `NightdriveNotifications/` (the Notification Service Extension that decrypts a push) and a
  package of its own for its tests: `PushCrypto` (RFC 8291, ported from Ferry's FerryKit), `PushKeychain` (the keys in
  the keychain group the extension shares, its team read by `KeychainTeam`; the state, this device's only, beside
  them), `PushMessage` (the payload, the tap's target and the page's event), `PushRelay` (Ferry's relay API), `PushComputer` (the computer's `/api/push`), `PushState` + `PushRegistrar` (keeping
  every computer subscribed), `RemindAction` (a reminder's Done and Later: to the computer, and when it doesn't answer
  through the Hub, Nightdrive #5734: `Hub/RemindAnswer` writes `answers/HOST/ID.json`, protocol.md › Through the Hub,
  straight to the Hub, not into the copy). The extension takes the same reminder's earlier notification away, so one told
  by the computer and the Hub both is one on the screen. `NightdriveUITests/` holds the UI test tools/push-sim.sh runs.
- `Nightdrive.xcodeproj`: hand-written like Ferry's (`~/Projects/ferry/ios`), file-system-synchronized: a new file in
  `Nightdrive/` needs no edit, a new target does.
- `PrivacyInfo.xcprivacy` (the app's, and NightdriveNotifications' own): the required-reason APIs a release uses
  (UserDefaults CA92.1, file timestamps C617.1, #5623; disk space E174.1 for Podcasts' downloads, #5741). A new one (boot time…) gets its entry there.
  The app's also declares the push token the relay keeps (Device ID, not linked, no tracking, #5816), as App Store
  Connect's answers do: change both together.
- Bundle ID `sh.nightdrive.app`, team 279G2UNHPN (Feature's, Ferry's), shown as *Nightdrive*.

**Building** (Xcode is only on the Mac; the code is written on Linux)
- The Mac's ssh address goes in `.mac` (git-ignored) or `$NIGHTDRIVE_MAC`; `tools/mac.sh COMMAND` copies the tree there
  (`~/Projects/nightdrive-companion`) and runs COMMAND in it.
- `xcode-select` there points to the Command Line Tools: the scripts set `DEVELOPER_DIR` themselves.
- `tools/mac.sh tools/sim.sh "$(nightdrive companion url)"`: the debug build in the simulator with the real page (the
  Mac is on the tailnet as the same user), the probe's lines and `build/sim.png` (fetch it with scp). The simulator
  shows the user's real sessions: look, don't press anything.
- `tools/mac.sh tools/test.sh`: the packages' tests (the sync's, Web, Push, Desktop's start, the places' rules, Core), with the Hub's
  shared cases against its real server (mac.sh copies `../nightdrive-hub` there). `tools/mac.sh tools/hub-sim.sh`: the done-when of #4070 in the simulator, against a test
  Hub on the Mac's 127.0.0.1 (http only for loopback: `HubAddress`; ATS leaves IP addresses alone, so no
  `NSAllowsLocalNetworking`, #5623). Background refresh
  doesn't run in the simulator.
- `tools/mac.sh tools/web-sim.sh`: #4071's done-when in the simulator, against Companion's demo on the Mac
  (python3.12; mac.sh copies `$NIGHTDRIVE_COMPANION_WEB`, by default `../../dotfiles/config/companion`, to
  `../nightdrive-companion-web`). The speech-recognition dialog stays over its screenshots (simctl can't grant it).
- `tools/mac.sh tools/tasks-sim.sh`, `notes-sim.sh`, `inbox-sim.sh`: Tasks, Notes and Inbox through a test Hub with the
  computer's Companion off, against the page in `../nightdrive-companion-web` (dev's, by default).
- `tools/mac.sh tools/snapshot-sim.sh`: the sessions' snapshot (Nightdrive #4073) through a test Hub: live with the
  computer on, read only with it off, a Tasks run's tile opening its task's page, live again (`build/snap-*.png`).
- `tools/mac.sh tools/ask-sim.sh`: #4422's done-when: with Companion's demo off, the home's Ask Claude tile lit and a
  request answered through a stand-in for the Hub's Ask Claude (`tools/hub-ask-demo.py`, `-hubask.url`); dimmed without it.
- `tools/mac.sh tools/added-sim.sh`: #4484's done-when: Companion's demo (its #4101 thread has two cards of tasks a run
  added, Nightdrive's web/addedcard.js) and AddedUITests opening #4101's page from the home's Tasks tile, pressing Do
  task on one card and Undo on the other (`build/added-*.png`). From a task's worktree, set `NIGHTDRIVE_COMPANION_WEB`
  to the dotfiles worktree's config/companion when the page's change is there.
- `tools/mac.sh env NIGHTDRIVE_DOTFILES=DIR tools/here-sim.sh`: the Maps view's location button (Nightdrive #6022) on a
  simulator of its own, against Companion's demo from a copy of Nightdrive on the Mac: iOS's question at the press, the
  list counted from the device, and a refusal that opens iOS's Settings (`HereUITests`).
- `tools/mac.sh tools/push-sim.sh`: #4360's notification end to end: a test computer (`tools/push-computer.py`:
  Companion's demo with the push endpoints), Ferry's relay code as Companion's relay handing pushes over with simctl,
  and the UI test that allows notifications, waits for the subscription, and taps the banner (task #40's page opens).
  The simulator doesn't run notification service extensions for a simctl push (checked on iOS 27): the banner there is
  the relay's fallback; the title and body show only on a device, through the real relay (Nightdrive #4359). It then
  sends pushes with a forged unencrypted `notice`: the tap and Done must go by the encrypted payload (#5772).
- `tools/mac.sh tools/remind-sim.sh`: a reminder's buttons (Nightdrive #4498) pressed on its banner with the app in the
  background: two answered by the test computer, two it doesn't answer found on a test Hub (#5734). It and push-sim.sh
  share `tools/uitest-lib.sh`, can run at the same time, and make a simulator for the run (`RUNTIME` for another iOS than
  the newest): the push state in the Keychain outlives an uninstall, so on a used one iOS never asks (#5814).
- `tools/places-sim.sh` (run it on Linux, not through mac.sh): #5791's done-when: the simulator's location goes home → away →
  home and the reminder for arriving home comes, straight and through the Hub, also with the app ended. The computer is
  Nightdrive's own places, reminders and bus in a throwaway home here (`tools/places-computer.py`), which the simulator
  reaches over ssh. On iOS 26.5: the iOS 27.0 simulator watches no regions (`isMonitoringAvailable` is false, so the
  app hides the switch there).
- `tools/mac.sh tools/desktop-sim.sh HOST PORT USER PASSWORD`: #4363's done-when in the simulator: a test computer
  (`tools/desktop-computer.py`) hands out a test wayvnc's screen, e.g. a Nightdrive sandbox's on the tailnet (`nightdrive
  sandbox --name N vnc`, then wayvnc again with a config of `enable_auth`, `relax_encryption`, `username`, `password`);
  the UI test taps the page's Desktop card, taps the screen's right half and types a line there. What the tap and the
  keys did is checked in the sandbox (`hyprctl activewindow`, the typed command's file). With no arguments (`- DEVICE`
  for another simulator) only #4396's test runs: Extend's request, the pick kept, an old Nightdrive.
- `tools/mac.sh tools/start-sim.sh`: #4392's cold start in the simulator, against Companion's demo on, off (refused)
  and out of reach (SIGSTOP: a computer gone from the tailnet): DebugStartProbe's ms from the process's start to the
  home's first frame, the screen filmed and its frames at 0.2 s steps in `build/start-*.png`, a flat (blank) one
  counted; `START_UITEST=1` runs StartUITests after each, `CONFIG=Release` times a release build. It uses a simulator
  of its own ("Nightdrive start", made the first time) in light mode, where a plain launch screen is white.
- `tools/mac.sh tools/update-sim.sh OLD_APP [closed|open]`: #6043's done-when: an update in the simulator, the first
  opening of this build on an earlier one's data: 2700 made-up tasks, 600 of them changed as it opens, and 800 MB of
  Inbox pictures read whole (the scans' kept hashes gone), its memory's peak at most 700 MB (build 189: 1081). OLD_APP
  is the earlier commit's debug .app, built from a `git archive` of it.
- The app closed by itself and there is no crash report: iOS may have ended it for its memory (3.3 GB on an iPhone 16
  Pro Max), which can leave no .ips and no JetsamEvent (#6043). A paired Mac lists the phone's reports (`xcrun devicectl
  device info files --device UDID --domain-type systemCrashLogs`); what tells is the phone's own log, with the phone on a
  cable and unlocked: `sudo log collect --device-udid UDID --start TIME`, then SpringBoard's "Process exited" (its
  domain and code) and the kernel's "memorystatus: killing". Loops that read files with FileHandle need an
  `autoreleasepool` for each piece (HubFolder.hash).
- Installing an update, iOS changes the ctime of every file in the app's container (the size, times and inode stay), which
  the simulator doesn't: nothing kept may hang on a ctime (HubHashes, #6046). The Mac can read the TestFlight app's
  container for such questions (`xcrun devicectl device info files --domain-type appDataContainer --domain-identifier
  sh.nightdrive.app --subdirectory …`): `state/hashes/*.json` written again after an update means files were read again.
  Only counts and times: never the user's files.
- `tools/mac.sh tools/demo-sim.sh`: #5770's done-when: "Try the demo" on a clean install opens the demo's home, on a
  simulator made for the run (the keychain keeps the computers through an uninstall). Run it after a change to
  WebCopy's, AppScheme's or DemoProtocol's requests: a URLSession of its own must be given DemoProtocol.
- `tools/mac.sh tools/recorder-sim.sh`: #5514's done-when: the app's recorder driven by DebugRecorderProbe with no
  computer: saved after a pause, killed mid-recording and killed paused, each kept by the next rescue as far as it was
  written (a killed paused one loses its last second or so, AVAudioRecorder's buffer).
- `tools/mac.sh env NIGHTDRIVE_DOTFILES=DIR tools/awake-sim.sh`: what keeps the screen on (Nightdrive #5731): the
  browser's Wake Lock, the bridge's `awake` and Studio's Control in the demo, each with the app's idle timer.
- `tools/mac.sh tools/podcasts-sim.sh`: #5741's done-when: an episode plays in the background with the computer off and
  the computer goes on from the same place, one started there stops the phone's, and Up Next's downloads play with their
  server gone (`tools/podcasts-feeds.py`: made-up podcasts). `PODCASTS_UI=1` before it runs the other part: the page's
  view tapped, the screen locked and the lock screen's buttons pressed. mac.sh copies Nightdrive's Podcasts from beside
  `$NIGHTDRIVE_COMPANION_WEB`. The simulator's lock screen shows the player only with `playbackState` set, and doesn't
  draw its buttons' icons, though they press.
- `tools/demo-snapshot.sh` (on Linux): records Companion's demo into `Nightdrive/Demo/companion-demo.json` from
  Nightdrive's `config/companion` (`$NIGHTDRIVE_COMPANION_WEB`), with a throwaway home. Run it again when the page has
  changed enough that the demo looks old; Nightdrive's `demosnap_test.py` walks the page from such a snapshot.
- `tools/mac.sh tools/top-sim.sh ["iPad Pro 13-inch (M5)"]`: #5971's done-when: the status bar tapped over the home, a
  list, an open sheet and (an iPad) two columns, on Companion's demo.
- `tools/mac.sh ./build.sh`: TestFlight: an unsigned archive, signed on export and uploaded with the team's App Store
  Connect API key (ids in the Mac copy's `.env`, git-ignored), with no Apple account in Xcode and the login keychain
  locked (#4405). `tools/signing-check.sh` runs first and fails in one line when the key or the signing is missing.
  The key can't use the team's cloud-managed certificate (an Admin key could), so the signing is manual: an Apple
  Distribution certificate of the Mac's own in `~/Library/Keychains/team-distribution.keychain-db` (made once by
  `tools/mac.sh tools/signing-setup.sh`, its password in `~/.appstoreconnect/signing.env`; Ferry's build.sh uses it
  too) and App Store profiles "<bundle> App Store (API)" that `tools/profiles.py` keeps for it (`tools/asc.py`: one
  API call). `--export-only` signs the ipa without uploading. Each upload spends a build number (100 + commit count):
  commit first. (build.sh needs a real `.git` on the Mac: from a task's worktree, mac.sh copies only its `.git` file.)
- No signing keys, API keys, ssh addresses or tailnet names in the repo. It goes public on GitHub
  (nightdrive-sh/nightdrive-companion, Nightdrive #5620): no personal content either, in code, tests, the demo,
  pictures or commit messages (made-up names, `laptop.tailnet.ts.net`, `/home/someone`).
- CI (`.github/workflows/ci.yml`): on Linux `.github/ci/check.py --secrets` (bash -n and shellcheck on every script
  with no baseline, the Python tools and data files parse, gitleaks over the history with `.gitleaks.toml`), run it
  before committing a script; on macOS `tools/test.sh` against nightdrive-hub's main.

**Behaviour worth knowing**
- WKWebView has `webkitSpeechRecognition` and grants it without the page asking, once the app has the microphone
  (checked in the simulator, 2026-11-19). `navigator.standalone` is false, so the page leaves the left edge to the web
  view's back gesture (`allowsBackForwardNavigationGestures`), which the page's history steps use.
- The browser's Wake Lock is there on nightdrive:// (a secure context), but a request without a touch is refused
  (`NotAllowedError`, iOS 26.5's simulator, 2026-12-23): the page keeps the screen on with the bridge's `awake` (#5731).
- Ask Claude with the computer off (#4422): hub-ask is the Hub's host on port 8471 (`tailscale serve`, Nightdrive's
  config/hub/ask); the app only passes `/api/ask…` there, and the page (askdata.js) asks its `/api/ask/state` itself.
- Links to other sites open in Safari; the computer's page only stays in the app.
- The start (#4392): the launch screen (Info.plist's UILaunchScreen: LaunchBackground, LaunchMark) and StartCover are
  the same picture, so it goes from one to the page with no blank frame. The page's first load is served from the copy
  at once (AppScheme), not after a look at the computer: that look took up to its 6 s timeout with the computer out of
  reach, a black screen. ~0.8 s from the process's start to the home in the simulator, ~0.3 s of it WebKit launching
  the page's web content process (a warm-up web view made earlier didn't shorten it: each view gets its own).
