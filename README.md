# Pillowcast

A native Mac app for watching your Plex Media Server, made for falling asleep to a show.

## Features

- **Sleep timer:** 15 to 120 minutes, or "when this video ends". It only counts down while the video plays. Over the last minute it fades the sound out, then pauses and saves your place. It can also turn off the display or put the Mac to sleep.
- **Picture in Picture** (⌥⌘P), plus a **mini player** (⇧⌘M): a small window that stays on top of everything else, in the corner of the screen.
- **Skip Intro / Skip Credits** buttons (S), with an option to skip intros automatically. They appear when your Plex server has detected intros and credits, which is a Plex Pass feature.
- **Playback speed** from 0.5× to 2× ([ and ]). Voices keep their normal pitch.
- **Plex Home profiles:** switch between the people on your account, with their PINs.
- Resume where you left off, autoplay the next episode, audio and subtitle choice, search, and media keys.

## Build

Needs macOS 15 or later and Apple's Command Line Tools (`xcode-select --install`). Full Xcode isn't needed.

```bash
./scripts/build.sh
open build/Pillowcast.app
```

## Notes

- You sign in on plex.tv in your browser, so the app never sees your password. Your Plex token is kept in the macOS Keychain.
- Files in MP4 or MOV format play directly. Anything else is converted by your Plex server as it plays.
- Pillowcast isn't made by or connected with Plex, Inc.
