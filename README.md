# Nightdrive for iPad and iPhone

Nightdrive's Companion as an app: your Claude Code sessions, Dictate and your Actions, from the computer running
[Nightdrive](https://nightdrive.sh), over Tailscale. The app is a thin native shell: the views are Companion's own web
page on the computer (Nightdrive's `config/companion/web`, `docs/companion.md`), and the app adds what a web app can't
have. Today that is a microphone permission that stays: iOS asks once, for the app, and the page never asks again.
Next: native dictation, the iPad as the computer's microphone, notifications, the desktop over VNC, Face ID.

## Using it

1. On the computer, turn Companion on (Settings › Companion, or `nightdrive companion on`). It shows the address,
   `https://<computer>.<tailnet>.ts.net:8443`.
2. Tailscale on, on the iPad or iPhone too, logged in as the same user.
3. Open the app and type or paste the address. It remembers it.

Only the computer's own Tailscale user gets in, as with the web app. If the computer can't be reached, the app says why,
with *Try again* and *Change computer*.

## Building

The app is built on a Mac with Xcode 27 (iOS 26, Swift 6). The project is hand-written with file-system-synchronized
groups: a new file in `Nightdrive/` needs no project edit.

- `./build.sh`: archive, sign and upload to TestFlight (`--archive-only` to check the build without credentials).
- `tools/sim.sh URL`: the debug build in the simulator, with the page at URL and a check of what the page gets
  (speech recognition, microphone), and a screenshot.
- `tools/mac.sh COMMAND`: from another machine, copies the tree to the Mac and runs COMMAND there.
