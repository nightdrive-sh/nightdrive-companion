# Nightdrive for iPad and iPhone

Nightdrive's Companion as an app: your Claude Code sessions, Dictate and your Actions, from the computer running
[Nightdrive](https://nightdrive.sh), over Tailscale. The app is a thin native shell: the views are Companion's own web
page (Nightdrive's `config/companion/web`, `docs/companion.md`), and the app adds what a web app can't have:

- **It opens with the computer off.** The app keeps a copy of the page, brought up to date whenever the computer
  answers (only the files that changed), and opens it from there. The computer's parts (Sessions, Dictate, Actions)
  dim and say *isn't on* and when it was last seen; a change to the page reaches the app without a new build.

- **The microphone, once.** iOS asks once, for the app, and the page never asks again (a web app on the home screen
  asks now and then).
- **Native dictation.** The page's hold-to-talk buttons use Apple's speech recognition on the device, through a bridge
  the app gives the page (Nightdrive's `config/companion/protocol.md` › The app).
- **The computer's microphone.** With the computer's lid closed, its dictation key listens through the app while it is
  open in front: it shows *Listening for <computer>*, and keeps the screen on while charging (`docs/companion.md`).

- **Several computers and the Hub.** It keeps their addresses in the Keychain and shows whether each answers; tap
  the computer's name on the page to pick another or set the Hub's.
- **Its own copy of Tasks from the [Hub](https://github.com/nightdrive-sh/nightdrive-hub).** Synced while it is open
  (another device's change is here within a second), when it goes to the background, and now and then in the
  background; a change made without the Hub waits in the copy and goes when it answers. The page's Tasks tab reads
  and writes that copy, never the computer: tasks are listed, added, ticked and edited with the computer off and with
  no network. A task edited on two devices is merged field by field, as Nightdrive's Tasks does (the Hub's shared
  cases hold both to it), and the fields the app doesn't know are kept as they came.
- **Its own copy of Notes from the Hub**, synced the same way. The page's Notes view reads and writes it: notes are
  listed, searched, read and written with the computer off and with no network. As between Nightdrive's computers, a
  note edited here and elsewhere before they synced is kept twice, this device's as "Title (iPhone)", and a note
  renamed on one side and edited on the other keeps the edit under its new name.

- **A demo, with no computer.** *Try the demo* on the computers' screen adds a made-up computer, answered from inside
  the app (a recording of Companion's demo): sessions, tasks, notes, inbox, calendar and music to look around, and
  nothing sent anywhere. What would act on a computer says it's the demo. Swipe it away like any computer.

It is in TestFlight for now.

## Using it

1. On the computer, turn Companion on (Settings › Companion, or `nightdrive companion on`). It shows the address,
   `https://<computer>.<tailnet>.ts.net:8443`.
2. Tailscale on, on the iPad or iPhone too, logged in as the same user.
3. Open the app and type or paste the address. It remembers it; more computers and the Hub's address (what the
   Hub's install printed, `https://hub.<tailnet>.ts.net:8470`) are on the same screen, under the computer's name.

Only the computer's own Tailscale user gets in, as with the web app. If the computer can't be reached, the app says why,
with *Try again* and *Change computer*.

## Building

The app is built on a Mac with Xcode 27 (iOS 26, Swift 6). The project is hand-written with file-system-synchronized
groups: a new file in `Nightdrive/` needs no project edit.

- `./build.sh`: archive, sign and upload to TestFlight (`--archive-only` to check the build without credentials).
- `tools/sim.sh URL`: the debug build in the simulator, with the page at URL and a check of what the page gets
  (speech recognition, microphone), and a screenshot.
- `tools/test.sh`: the Hub sync's tests (`swift test`): the Hub's shared cases and the sync against a real Hub, the
  [nightdrive-hub](https://github.com/nightdrive-sh/nightdrive-hub) repo's server, from `../nightdrive-hub`.
- `tools/web-sim.sh`: the page's copy in the simulator against Companion's demo: opened from the copy, with the
  computer off, and a changed file at the next open.
- `tools/hub-sim.sh`: the sync in the simulator against a test Hub: the copy, a change waiting while the Hub is
  away, and sent when it is back.
- `tools/tasks-sim.sh`: the Tasks tab in the simulator against a test Hub, a computer synced to it and Companion's
  demo: with the computer's Companion off and the Hub away, a task added and another ticked; the Hub back, both on the
  computer, and the new one's number in the app.
- `tools/notes-sim.sh`: the Notes view in the simulator the same way: with the computer's Companion off and the Hub
  away, a note edited and a new one written; the Hub back, both in the computer's `~/Notes`; a note edited on both
  sides kept as two files.
- `tools/mac.sh COMMAND`: from another machine, copies the tree (and `../nightdrive-hub`, and Nightdrive's Hub and
  Tasks code from `../dotfiles` or `$NIGHTDRIVE_DOTFILES`) to the Mac and runs COMMAND there.
