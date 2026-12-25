<div align="center">

<img src="docs/icon.png" width="128" height="128" alt="Pillowcast icon">

# Pillowcast

**A Plex player for falling asleep to a show.**

A sleep timer that fades the sound out, a "Still watching?" check, and it remembers where you dozed off.
For Mac, Windows, Android and Android TV.

[![Build and test](https://github.com/sadirhossain0/pillowcast/actions/workflows/build.yml/badge.svg)](https://github.com/sadirhossain0/pillowcast/actions/workflows/build.yml)
[![Latest release](https://img.shields.io/github/v/release/sadirhossain0/pillowcast?label=release&color=8b7cf6)](https://github.com/sadirhossain0/pillowcast/releases/latest)
![Platforms](https://img.shields.io/badge/platforms-macOS%20%7C%20Windows%20%7C%20Android%20%7C%20Android%20TV-4b4470)

[<img src="https://img.shields.io/badge/Mac-Apple%20Silicon-1f1b2e?style=for-the-badge&logo=apple&logoColor=white" alt="Download for Mac with Apple Silicon">](https://github.com/sadirhossain0/pillowcast/releases/latest/download/Pillowcast-mac-apple-silicon.dmg)
[<img src="https://img.shields.io/badge/Mac-Intel-1f1b2e?style=for-the-badge&logo=apple&logoColor=white" alt="Download for Mac with Intel">](https://github.com/sadirhossain0/pillowcast/releases/latest/download/Pillowcast-mac-intel.dmg)
[<img src="https://img.shields.io/badge/Download-Windows-1f1b2e?style=for-the-badge&logo=windows&logoColor=white" alt="Download for Windows">](https://github.com/sadirhossain0/pillowcast/releases/latest/download/Pillowcast-windows.zip)
[<img src="https://img.shields.io/badge/Download-Android%20%26%20TV-1f1b2e?style=for-the-badge&logo=android&logoColor=white" alt="Download for Android and Android TV">](https://github.com/sadirhossain0/pillowcast/releases/latest/download/Pillowcast-android.apk)

<br>

<img src="docs/screenshots/home.jpg" width="880" alt="Pillowcast home screen, with Continue Watching at the top">

</div>

## Contents

- [Screenshots](#screenshots)
- [Features](#features)
- [Install](#install)
- [Keyboard shortcuts and links](#keyboard-shortcuts-and-links)
- [Build from source](#build-from-source)
- [Privacy](#privacy)

## Screenshots

<table>
  <tr>
    <td width="50%"><img src="docs/screenshots/sleep-timer.jpg" alt="The sleep timer menu over a playing episode"><br><sub><b>Sleep timer.</b> Stop after a set time, at the end of this video, or after a few more episodes.</sub></td>
    <td width="50%"><img src="docs/screenshots/sleep-well.jpg" alt="The Sleep well screen after playback stopped"><br><sub><b>Sleep well.</b> When playback stops, it offers to go back to where you dozed off.</sub></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/screenshots/show.jpg" alt="A show's page with Play, Mark Watched, Sleep Mix and Play Privately"><br><sub><b>Show page.</b> Add a show to your Sleep Mix, or watch it privately.</sub></td>
    <td width="50%"><img src="docs/screenshots/up-next.jpg" alt="The Up next card near the end of an episode"><br><sub><b>Up next.</b> The next episode starts by itself, and the sleep timer keeps counting.</sub></td>
  </tr>
</table>

## Features

### For bedtime

- **Sleep timer.** 15 minutes to 2 hours, when this video ends, or after 1 to 3 more episodes. It only counts down while the video plays. Over the last minute the sound fades out, then the video pauses and your place is saved. It can also turn the screen off or put the computer to sleep.
- **Still watching?** If nobody has touched the device for a while (you choose how long), Pillowcast asks, then turns the sound down and pauses a minute later.
- **Where you dozed off.** When playback stops with nobody around, Pillowcast remembers the last moment you were awake. The next morning, Home offers to pick up from there. Episodes that played on while you slept can be left unwatched.
- **Bedtime look.** The picture slowly dims and warms near the end of the sleep timer.
- **Sleep Mix.** Pick a few comfort shows, and Pillowcast plays random episodes from them with a sleep timer.

### Watching

- Resume where you left off, autoplay the next episode, and choose audio and subtitles.
- **Skip Intro / Skip Credits** buttons, with an option to skip intros automatically. They appear when your Plex server has detected intros and credits, which is a Plex Pass feature.
- **Playback speed** from 0.5× to 2×. Voices keep their normal pitch.
- **Private viewing.** Watch without changing your watch history or Continue Watching.
- **Picture in Picture** on Mac and Android, and a **mini player** on Mac and Windows: a small window in the corner that stays on top. It can be see-through and let clicks pass to the windows below.
- **Keep on Top** for the normal player window.

### Your Plex

- Sign in on plex.tv in your browser, or with a short code at plex.tv/link on a TV.
- Several servers, search, playlists, and **Plex Home profiles** with their PINs.
- Media keys, and `pillowcast://` links for Shortcuts, Raycast or scripts.

### On each platform

| | Mac | Windows | Android phones and tablets | Android TV |
|---|:-:|:-:|:-:|:-:|
| Sleep timer, Still watching?, Sleep Mix | ✓ | ✓ | ✓ | ✓ |
| Picture in Picture | ✓ | | ✓ | |
| Mini player and Keep on Top | ✓ | ✓ | | |
| Turn the screen off or sleep the computer | ✓ | ✓ | | |
| Remote control navigation | | | | ✓ |
| `pillowcast://` links | ✓ | ✓ | ✓ | ✓ |

The Mac app is native Swift (`Sources/`), the Windows app is native C# with WinUI 3 (`pillowcast-windows/`), and Android phones, tablets and Android TV share one native Kotlin app (`pillowcast-android/`), all with the same features. The Flutter app they replace (`pillowcast-flutter/`) is only used for tests on Linux.

## Install

Download from the [latest release](https://github.com/sadirhossain0/pillowcast/releases/latest).

**Mac** (macOS 15 or later). Download **Apple Silicon** for a Mac with an M-series chip, or **Intel** for an older one (Apple menu → About This Mac shows which). Open the disk image and drag Pillowcast onto Applications. The app isn't notarized by Apple, so the first time, open it, then go to **System Settings → Privacy & Security** and click **Open Anyway**.

**Windows** (64-bit). Unzip `Pillowcast-windows.zip` anywhere and run `pillowcast.exe`. Windows SmartScreen may warn that the app isn't signed: click **More info → Run anyway**.

**Android phones and tablets.** Open `Pillowcast-android.apk` on the phone and allow installing from this source when asked.

**Android TV.** The same APK. Install it with a file manager app on the TV, or from a computer with `adb install Pillowcast-android.apk`. Pillowcast then appears on the TV home screen.

Every APK is signed with the same Pillowcast key, so a newer one installs over the old one and you stay signed in.

### Updates

Pillowcast keeps itself up to date from this page's releases. It checks a few times a day and downloads a new version in the background. Every download is checked against GitHub's checksum before it's used.

- **Mac:** installs when you quit, or straight away with **Restart to Update**. It only installs an update signed with the same Pillowcast certificate. Pillowcast menu → **Check for Updates…**
- **Windows:** installs when Pillowcast next starts, or straight away with **Restart to Update**.
- **Android and Android TV:** Android asks before installing. The first time, it asks you to let Pillowcast install apps.

You can turn this off in Settings → Updates. For updates to work, keep the Mac app in Applications, and keep the Windows app in a folder you can change (not Program Files).

## Keyboard shortcuts and links

| | Mac | Windows |
|---|---|---|
| Play / pause | Space | Space or K |
| Back 10 s / forward 30 s | ← / → | ← / → |
| Volume | ↑ / ↓ | ↑ / ↓ |
| Mute | M | M |
| Full screen | F | F |
| Next episode | ⌘→ | Ctrl+→ or N |
| Skip Intro or Credits | S | S |
| Slower / faster / normal speed | [ / ] / `\` | [ / ] / `\` |
| Sleep timer | | T |
| Picture in Picture | ⌥⌘P | |
| Mini player | ⇧⌘M | Ctrl+Shift+M |
| Keep on Top | ⌃⌘T | Ctrl+Shift+T |
| Let clicks pass through the mini player | ⌃⌘L | Ctrl+Shift+L |
| Private viewing | ⌃⌘P | Ctrl+Shift+P |

On Android TV, with the controls hidden, left and right on the remote skip and OK plays or pauses. Back hides the controls first.

Links work from Shortcuts ("Open URLs"), Raycast, `open` in Terminal, or the Windows Run box once Pillowcast has run once:

```text
pillowcast://play?show=Friends&sleep=45   play a show with a 45-minute sleep timer
pillowcast://sleep?minutes=30             set the sleep timer
pillowcast://mix                          start your Sleep Mix
pillowcast://pause                        pause
```

## Build from source

Every push builds and tests all four apps on GitHub Actions. The tests sign in, browse, and play real video in the app on Linux, Windows, an Android phone emulator and an Android TV emulator, against a fake Plex server. Pushing a tag such as `v1.0.0` publishes a release once everything passes.

**Mac.** Needs macOS 15 or later and Apple's Command Line Tools (`xcode-select --install`). Full Xcode isn't needed.

```bash
./scripts/build.sh
open build/Pillowcast.app
```

**Windows.** Install the [.NET 10 SDK](https://dotnet.microsoft.com/download) and put `libmpv-2.dll` in `pillowcast-windows/libmpv` (the address and checksum are in `.github/workflows/build.yml`), then:

```powershell
cd pillowcast-windows
dotnet run --project App
dotnet test Tests
dotnet run --project App -p:UITest=true -- --out screenshots   # the whole app against a fake Plex server
```

**Android and Android TV.** With JDK 21 and the Android SDK:

```sh
cd pillowcast-android
./gradlew assembleRelease          # app/build/outputs/apk/release
./gradlew testDebugUnitTest        # rules, player and screens, without a device
./gradlew connectedDebugAndroidTest  # the whole app, on a device or emulator
```

**Tests of the Flutter app.** `flutter test` runs the unit tests. `flutter test integration_test -d <device>` runs the whole app against the fake Plex server in `test/support/fake_plex.dart`.

**Signing the APK.** Release APKs are signed with the key in the `ANDROID_KEYSTORE_BASE64` and `ANDROID_KEYSTORE_PASSWORD` repository secrets. Without them (in a fork, say) the APK is signed with a debug key and won't install over the real app. Keep a backup of the key: Android won't accept updates to an installed copy without it.

## Privacy

- You sign in on plex.tv in your browser, so Pillowcast never sees your password.
- Your Plex token is kept in the macOS Keychain or the Android Keystore, or on Windows in a file encrypted for your account.
- Pillowcast talks only to plex.tv and your own Plex servers. There's no tracking or analytics.

## Notes

- On the Mac, MP4 and MOV files play directly and anything else is converted by your Plex server as it plays. The Windows app plays nearly every format directly (it uses mpv), and only asks the server to convert when you pick a lower quality. The Android app plays what the phone or TV can decode, and your server converts the rest.
- The screenshots use made-up shows served by the test suite's fake Plex server.

<sub>Pillowcast isn't made by or connected with Plex, Inc. Plex is a trademark of Plex, Inc.</sub>
