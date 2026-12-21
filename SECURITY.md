# Security

The app reaches into a person's computer (their Claude Code sessions, commands they run with a tap, its screen) and
keeps a copy of their tasks, notes, messages and recordings, so a security problem in it matters. Thank you for
reporting one.

## Supported versions

| Version                                               | Supported                                       |
| ----------------------------------------------------- | ----------------------------------------------- |
| The latest build in TestFlight (later, the App Store) | Yes                                             |
| Older builds                                          | No: TestFlight and the App Store update the app |

Fixes are made in `main` and sent out in the next build as soon as they are ready, sooner if the problem is serious.

## Reporting a vulnerability

Please don't open a public issue or discussion for a vulnerability.

- **On GitHub:** this repository's **Security** tab › **Report a vulnerability**. Only the maintainer sees the report.
- **By email**, if you can't use GitHub: security@nightdrive.sh.

Tell what you found, how to reproduce it and what it lets someone do. The app's build (TestFlight shows it) or the
commit you built helps.

What counts: a web page other than the user's own computer reaching the app's bridges (the microphone, dictation, the
recorder, the screen) or the computer's API through the app; a hostile computer, Hub or notification relay reading or
writing files outside the app's own copies, or running code in the app; reading a notification's content without the
device's keys; another app on the device reaching the app's keychain items, copies or recordings; the app sending a
user's data anywhere they didn't set up.

Problems in Companion's web page or its server on the computer belong to
[Nightdrive](https://github.com/nightdrive-sh/nightdrive/security), and the Hub's to
[nightdrive-hub](https://github.com/nightdrive-sh/nightdrive-hub/security); reported here, they are passed on.

## What happens next

- You get a reply within a week.
- Once the problem is confirmed, it is fixed and a build is sent out, and you hear when.
- The fix is announced in the release notes, with your name if you'd like.

How soon a fixed build is out, counted from the confirmation (Apple's review can add a day or two):

| Severity                                                                                             | Fix released        |
| ---------------------------------------------------------------------------------------------------- | ------------------- |
| Critical: someone other than the user reads their data or acts on their computer through the app     | Within 7 days       |
| High: the same, but it needs a step of the user's (opening a link, adding a computer someone gave)   | Within 30 days      |
| Medium and low                                                                                       | In the next build   |

A one-person project can miss these: if it does, you hear why and when instead.

## The EU's Cyber Resilience Act and NIS2

The app is free, open-source software, made and given away without payment, sales, paid support or data collection.
As we understand them, the Cyber Resilience Act (EU 2024/2847) doesn't apply to free software that isn't supplied in
the course of a commercial activity, and NIS2 (EU 2022/2555) concerns organisations in its sectors, not software like
this. The app therefore makes no CRA declaration of conformity. It still handles vulnerabilities as above. This is our
reading, not legal advice.
