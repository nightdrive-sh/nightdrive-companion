# TestFlight: the public beta

What goes into App Store Connect › TestFlight for *Nightdrive* (`sh.nightdrive.app`) before its first build goes to
Beta App Review and an external group with a public link (Nightdrive #4996; Ferry's beta is the model, its texts in
`~/Projects/ferry-design/app-store/testflight.md`). Every text below is ready to paste: the part inside each code block.
English (U.S.). Approval doesn't publish the link: the group's public link is turned on separately.

The build must have *Try the demo* (DemoProtocol), which the review notes send the reviewer to.

## Before it goes to review

- `https://nightdrive.sh/companion/privacy/` answers (nightdrive-website's branch `companion-privacy`). Apple opens it
  during review.
- The relay `notify.nightdrive.sh` has the per-device limits (Ferry's relay, branch `task/4996`), as the privacy policy
  says, and `/health` answers `ok`.

## Test Information

| Field | Value |
| --- | --- |
| Feedback Email | `hello@nightdrive.sh` |
| Marketing URL | `https://nightdrive.sh` |
| Privacy Policy URL | `https://nightdrive.sh/companion/privacy/` |

### Beta App Description (4000)

```
Nightdrive is a fast, keyboard-driven desktop for Fedora Linux that works hand in hand with Claude Code. This app is its companion for iPhone and iPad: your computer's Claude Code sessions, tasks, notes and inbox in your hand, a big dictation button that types on the computer, and buttons for your own actions.

• Answer Claude's questions and permission requests, write or dictate to a session, stop it
• Tasks and Notes, also with the computer off (through your own Nightdrive Hub)
• Dictate into whatever has the keyboard on the computer, with Apple's speech recognition
• Notifications when a session asks or a task is ready, end-to-end encrypted
• The computer's own screen, and the iPad as an extra screen beside it

This is a beta of a free, open-source app. It has no account and no cloud: it talks to your own computer over your own Tailscale network, which connects your devices and encrypts everything between them. Each computer answers only you.

WHAT YOU NEED
• A computer running Nightdrive (free, nightdrive.sh), with Settings › Companion turned on
• Tailscale on the computer and on this device, signed in as the same user
• Then type the computer's name in the app, as Settings › Companion shows it

No computer yet? Tap "Try the demo" to look around a made-up one.

FEEDBACK
Take a screenshot and send it from TestFlight, or write to hello@nightdrive.sh.
```

### What to Test (4000, for the first build)

```
Thank you for trying Nightdrive's app. With your own computer, please try:
• Setup: the computer's address from Settings › Companion, typed or pasted
• A Claude Code session: answer a question or a permission request, write and dictate to it
• Dictate: hold the button and talk, and see the words typed on the computer
• Tasks and Notes, also with the computer off if you have a Nightdrive Hub
• Notifications: turn them on (tap the computer's name at the top), lock the computer, and let a session ask something

Something odd or confusing? Take a screenshot and send it from TestFlight, or write to hello@nightdrive.sh.
```

## Beta App Review Information

| Field | Value |
| --- | --- |
| Sign-in required | **No** (uncheck it: the app has no account) |
| Contact first and last name | Jari Lehtinen |
| Contact phone | Jari's, with the country code (+358 …) |
| Contact email | `hello@nightdrive.sh` |

### Review Notes (4000)

```
This is a public beta of Nightdrive's app, free and open source. It needs no account. To see it work without any setup, tap "Try the demo" on the first screen.

THE DEMO (for review)
The demo is a made-up computer answered from inside the app: it uses no network and sends nothing. A "Demo" label at the top says so. What would act on a real computer (sending text, Allow, a new task) shows "This is the demo: with your own computer, this happens there." To leave it, tap the computer's name at the top and swipe "Demo" away.

Things to try in the demo:
1. The home screen: tiles for Tasks, Today (the calendar), Now playing, Sessions, Ask Claude, Inbox and Notes.
2. Tasks: tap the tile. The sidebar has Needs you, Today, Upcoming and the projects; tap a task to open its page with Claude's conversation.
3. Sessions: Claude Code sessions on the computer, one asking a question with choices; "Show" opens a session's conversation.
4. Inbox and Notes: open a message or a note.
5. Dictate: hold the big microphone button and talk. Apple's speech recognition shows the words (allow the microphone and speech recognition when asked); in the demo they aren't sent.

WHY REAL USE NEEDS TAILSCALE
The app is a remote for the user's own computer, which runs Nightdrive, our free desktop for Fedora Linux (nightdrive.sh). It has no server for that content: the device talks straight to the user's own computer. Tailscale, a VPN app on the App Store, connects the device and the computer inside the user's own private network (tailnet), encrypts the traffic and keeps the computer off the internet: each computer answers only its owner's Tailscale login. That is the app's security model, so there is deliberately no way to reach a computer outside Tailscale, and we can't lend a reviewer a computer of ours without adding them to our private network.

Real setup, for reference: install Tailscale on the device and the computer and sign in as the same user, turn on Settings › Companion on the computer, then type the address it shows (https://computer.tailnet.ts.net:8443) in the app.

NOTIFICATIONS
A computer's notifications reach the device through our push relay (notify.nightdrive.sh), which holds the APNs key. They are end-to-end encrypted for the device (Web Push, RFC 8291); the relay can't read them and keeps only the device's push token. The demo sends none.

PERMISSIONS
Microphone and speech recognition: only while the user holds Dictate or Answer, or keeps the app open as the computer's microphone. Camera and photos: only for a picture the user adds to a task or a message. Notifications: a computer's questions, reminders and finished tasks. Location, Always: only after the user turns on "Tell when I arrive or leave" on the computers' screen (tap the computer's name at the top). iOS's region monitoring watches a circle around each location the user has named, for reminders like "when I come home"; the user's own computer is told only that the device came or left (through the user's own Hub, a server they run, while that computer is off). A position is sent only when the user taps "Set to where I am now", as that location's centre, to the user's own computer. Location, While Using: also when the user taps the location button in Maps, which shows the position on the map; it is used on the device only and not sent. The demo has no locations.

The app is made by Nightdrive (Feature Design Oy is the developer). Questions: hello@nightdrive.sh
```

## Export compliance

`Info.plist` has `ITSAppUsesNonExemptEncryption = NO`: the app uses only the system's HTTPS and the standard Web Push
encryption (RFC 8291) through Apple's CryptoKit, exempt as Ferry's is. If App Store Connect asks anyway: "Yes" →
"None of the algorithms mentioned above".

## Afterwards

- The group's public link goes into Nightdrive's `docs/companion.md` (Turning it on › Nightdrive's iOS app, and the
  README's line), the website's front page (#4457) and the release notes (#3484).
- A later build of the same version goes to the external group without a new review, usually; a new version's first
  build is reviewed again.
