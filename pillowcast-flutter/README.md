# Pillowcast for Windows, Android and Android TV

The Flutter version of Pillowcast. It has every feature of the Mac app; see the [main README](../README.md).

```
lib/core      Plex API, models, settings, sleep timer, bedtime features, links, platform code
lib/state     the signed-in account, servers and profiles; running pillowcast:// links
lib/player    the player (media_kit / mpv), window modes, idle detection
lib/ui        screens
test          unit tests, and a fake Plex server (test/support/fake_plex.dart)
integration_test  the whole app against the fake server, playing real video
```

```bash
flutter test                                   # unit tests
flutter test integration_test -d windows       # or -d linux, or an Android device
flutter run -d windows                         # or an Android device; --dart-define=PILLOWCAST_TV=true previews the TV layout
```
