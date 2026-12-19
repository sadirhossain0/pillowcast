# Pillowcast

A Plex player made for falling asleep to a show. There's a native Mac app, and one app for Windows, Android phones and tablets, and Android TV, with the same features.

| | Where | Download |
|---|---|---|
| Mac | `Sources/` (Swift) | `Pillowcast-mac` |
| Windows | `pillowcast-flutter/` (Flutter) | `Pillowcast-windows` |
| Android phones, tablets and Android TV | `pillowcast-flutter/` (Flutter) | `Pillowcast-android` (one APK for all of them) |

Every push builds all of them on GitHub Actions: open a run under **Actions → Build and test** and download from **Artifacts**.

## Features

- **Sleep timer:** 15 to 120 minutes, or "when this video ends". It only counts down while the video plays. Over the last minute it fades the sound out, then pauses and saves your place. It can also turn off the display or put the Mac to sleep.
- **Still watching?** If nobody has touched the Mac for a while (you choose how long), Pillowcast asks, then turns the sound down and pauses a minute later.
- **Where you dozed off:** when playback stops with nobody at the Mac, Pillowcast remembers the last moment you were awake. The next morning, Home offers to pick up from there. Episodes that played on while you slept can be left unwatched.
- **Bedtime look:** the picture slowly dims and warms near the end of the sleep timer.
- **Sleep Mix:** pick a few comfort shows, and Pillowcast plays random episodes from them with a sleep timer.
- **Private viewing** (⌃⌘P): watch without changing your watch history or Continue Watching.
- **Picture in Picture** (⌥⌘P), plus a **mini player** (⇧⌘M): a small window that stays on top of everything else, in the corner of the screen. The mini player can be see-through and can let clicks pass to the windows below (⌃⌘L).
- **Keep on Top** (⌃⌘T) for the normal player window.
- **Links for Shortcuts:** `pillowcast://play?show=Friends&sleep=45`, `pillowcast://sleep?minutes=30`, `pillowcast://mix`, `pillowcast://pause`. Run them from Shortcuts ("Open URLs"), Raycast or `open` in Terminal.
- **Skip Intro / Skip Credits** buttons (S), with an option to skip intros automatically. They appear when your Plex server has detected intros and credits, which is a Plex Pass feature.
- **Playback speed** from 0.5× to 2× ([ and ]). Voices keep their normal pitch.
- **Plex Home profiles:** switch between the people on your account, with their PINs.
- Resume where you left off, autoplay the next episode, audio and subtitle choice, search, and media keys.

## Windows, Android and Android TV

Everything above is in this app too, with these differences:

- **Windows:** the same keyboard shortcuts with Ctrl in place of ⌘ (Ctrl+Shift+M mini player, Ctrl+Shift+T keep on top, Ctrl+Shift+L click-through, Ctrl+Shift+P private viewing). Media keys work. "Still watching?" counts time away from the whole computer, and the sleep timer can turn the screen off or put the PC to sleep. `pillowcast://` links work from the Run box, shortcuts or scripts once Pillowcast has run once.
- **Android phones and tablets:** Picture in Picture, by button or automatically when you leave the app.
- **Android TV:** the app appears on the TV home screen. Sign in by entering a short code at plex.tv/link on your phone. The remote works everywhere: with the controls hidden, left and right skip, and OK plays or pauses. Back hides the controls first.
- To install the APK, allow installing from unknown sources. On a TV, a file manager or `adb install Pillowcast-android.apk` does it.
- Every APK built on `main` is signed with the same Pillowcast key, so a newer one installs over the old one and you stay signed in. The key is kept in the repository's `ANDROID_KEYSTORE_BASE64` and `ANDROID_KEYSTORE_PASSWORD` secrets. Keep a backup: without that key, Android won't accept updates to an installed copy.
- Unzip `Pillowcast-windows.zip` anywhere and run `pillowcast.exe`. Windows may warn that the app isn't signed.

### Build it yourself

Install [Flutter](https://docs.flutter.dev/get-started/install), then:

```bash
cd pillowcast-flutter
flutter build windows       # on Windows
flutter build apk           # Android and Android TV
```

### Tests

`flutter test` runs the unit tests. `flutter test integration_test -d <device>` runs the whole app against a fake Plex server (`test/support/fake_plex.dart`). It signs in, browses, plays a real video, sets the sleep timer from the menu and by link, lets "Still watching?" pause it, plays the next episode, and stops at the end of an episode. CI runs this on Linux, Windows, an Android phone emulator and an Android TV emulator, and keeps screenshots.

## Build the Mac app

Needs macOS 15 or later and Apple's Command Line Tools (`xcode-select --install`). Full Xcode isn't needed.

```bash
./scripts/build.sh
open build/Pillowcast.app
```

## Notes

- You sign in on plex.tv in your browser, so the app never sees your password. Your Plex token is kept in the macOS Keychain, Windows Credential Manager, or the Android Keystore.
- On the Mac, files in MP4 or MOV format play directly and anything else is converted by your Plex server as it plays. The Windows and Android app plays nearly every format directly (it uses mpv), and only asks the server to convert when you pick a lower quality.
- Pillowcast isn't made by or connected with Plex, Inc.
