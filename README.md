# Nightdrive Companion for iPad and iPhone

The iOS app of [Nightdrive](https://nightdrive.sh)'s Companion: your Claude Code sessions, Tasks, Notes, Inbox, Deck,
dictation and your own buttons from the computer running Nightdrive, on an iPad or iPhone, over Tailscale from
anywhere.

**Get it:** [public beta in TestFlight](https://testflight.apple.com/join/RyMRtfJw). What it does and how to use it:
Nightdrive's [Companion guide](https://github.com/nightdrive-sh/nightdrive/blob/main/docs/companion.md).

## Requirements

- A computer running **Nightdrive 0.7** or newer, with Companion turned on (Settings › Companion, or
  `nightdrive companion on`). It shows the address, `https://<computer>.<tailnet>.ts.net:8443`.
- An **iPad or iPhone** with iOS 26 or newer.
- **Tailscale** on both, logged in as the same user. Only the computer's own Tailscale user gets in.
- Optional: a [Nightdrive Hub](https://github.com/nightdrive-sh/nightdrive-hub), for Tasks, Notes, Inbox, Recorder
  and Podcasts with the computer off.

## What the app adds

The views are Companion's own web page, from Nightdrive's repo (`config/companion/web`, its `protocol.md`); this app
is a thin native shell around it and does what a web page can't:

- **Opens with the computer off.** It keeps a copy of the page, updated whenever the computer answers, and opens it
  from there; the computer's parts dim and say when it was last seen. A change to the page needs no new app.
- **Its own copy from the Hub.** Tasks, Notes and Inbox are synced with the Hub in the app and in the background, and
  read and written with the computer off and no network; changes made offline wait and go when the Hub answers.
- **Microphone and dictation.** iOS asks once, and the page's dictation uses Apple's speech recognition on the device.
  With the computer's lid closed, the app can be the computer's microphone.
- **Recorder.** Records in the background, locked too, and sends the recording to the computer (or the Hub) for
  transcription.
- **Podcasts.** Plays on the device itself, locked and with the computer off, with the lock screen's controls and
  episodes downloaded for offline. How far you are goes through the Hub, so the computer goes on from the same place.
- **Notifications,** end-to-end encrypted: the relay can't read them (RFC 8291).
- **Locations,** off until you turn it on: iOS watches a circle around each location you have named, and the app tells your computer
  only that you came or left, for reminders like "when I come home". Where you are is sent only when you set a location there.
- **Where you are on the map** (Maps): only when you tap its location button. It stays on the device: neither your computer nor your Hub gets it,
  and the map services see only which part of the map you look at and search in.
- **The computer's screen** (Desktop): its screen over VNC, mirrored or as an extra display.
- **Several computers.** Their addresses are kept in the Keychain; tap the computer's name on the page to pick
  another or set the Hub's address.
- **A demo with no computer:** *Try the demo* on the computers' screen opens a made-up computer answered from inside
  the app.

## Building it yourself

The app is built on a Mac with **Xcode 27** (iOS 26 SDK, Swift 6). The project is hand-written with
file-system-synchronized groups: a new file in `Nightdrive/` needs no project edit. Its one dependency,
[RoyalVNCKit](https://github.com/royalapplications/royalvnc) (MIT), comes through Swift Package Manager, pinned by
revision.

1. Open `Nightdrive.xcodeproj` and pick your own team under *Signing & Capabilities* for the three targets (the
   project has Nightdrive's), and give the bundle id `sh.nightdrive.app` a prefix of yours if Xcode can't register it
   (the extension's is `<bundle id>.notifications`, the keychain group `<bundle id>.shared`).
2. Run the *Nightdrive* scheme on your device or a simulator.

A build signed by another team gets no notifications from Nightdrive's relay: Apple delivers them only to the team
that holds the push key. Everything else works the same.

### Tests

- `tools/test.sh`: the Swift packages' tests (`swift test` on a Mac): the Hub sync, the page's copy, notifications,
  the Desktop's start, the locations and the shell's rules (`Package.swift`). The sync's tests run against a real Hub, the
  [nightdrive-hub](https://github.com/nightdrive-sh/nightdrive-hub) server checked out beside this repo
  (`../nightdrive-hub`, or `$NIGHTDRIVE_HUB`).
- `tools/*-sim.sh`: end-to-end checks in the simulator, each against a test Hub or Companion's demo; the comment at
  the top of each says what it needs. `tools/mac.sh COMMAND` copies the tree to a Mac (its ssh address in `.mac` or
  `$NIGHTDRIVE_MAC`) and runs COMMAND there, for writing the code on another machine.
- `.github/ci/check.py`: what CI runs on Linux (ShellCheck, the Python tools' syntax, gitleaks); CI also runs the
  Swift tests on macOS.

`build.sh` is Nightdrive's TestFlight upload, with its own App Store Connect key and signing; you don't need it to
build the app.

## Contributing and security

Issues and pull requests are welcome. Changes to the views belong in
[Nightdrive's repo](https://github.com/nightdrive-sh/nightdrive) (`config/companion/web`), not here. To report a
vulnerability, see [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE). The bundled fonts keep their own licenses: Inter and JetBrains Mono under the SIL Open Font License
(`Nightdrive/Fonts`). The demo's copy of Companion's page carries the Lucide icons (ISC).
