import 'dart:async';

import 'package:flutter/foundation.dart';

import 'plex_models.dart';
import 'prefs.dart';

enum SleepEndAction {
  pause('Just pause'),
  displayOff('Pause and turn off the screen'),
  sleepDevice('Pause and put the computer to sleep');

  const SleepEndAction(this.title);
  final String title;

  static SleepEndAction get current =>
      values.firstWhere((a) => a.name == Prefs.instance.getString(Prefs.sleepAction), orElse: () => pause);
}

enum SleepMode { off, countdown, endOfItem }

/// Counts down only while the video plays. The last [fadeDuration] fades the sound; then [onFire].
class SleepTimer extends ChangeNotifier {
  SleepTimer({this.tick = const Duration(seconds: 1)});

  static const presets = [15, 30, 45, 60, 90, 120];
  /// What "snooze" adds: the +15 button, and the card after the timer paused playback.
  static const snoozeMinutes = 15;
  static const fadeChoices = [1, 3, 5, 10];
  /// Seconds before the end that the sound fades (Settings: 1 to 10 minutes).
  static double get fadeDuration {
    final minutes = Prefs.instance.getInt(Prefs.sleepFadeMinutes);
    return (minutes < 1 ? 1 : minutes) * 60.0;
  }
  final Duration tick;

  static String presetTitle(int minutes) => minutes < 60
      ? '$minutes minutes'
      : minutes % 60 == 0
          ? '${minutes ~/ 60} hour${minutes == 60 ? '' : 's'}'
          : '${minutes ~/ 60}½ hours';

  SleepMode mode = SleepMode.off;
  double remaining = 0;
  int? chosenMinutes;
  /// "After N more episodes": how many still play after the current video.
  int itemsLeft = 0;

  /// The countdown only runs while this is true (while video is actually playing).
  bool Function() isCounting = () => true;
  void Function(double remaining) onTick = (_) {};
  void Function() onFire = () {};
  /// A countdown or "stop after" was just set.
  void Function() onStart = () {};
  Timer? _ticker;

  bool get isActive => mode != SleepMode.off;
  bool get fadeOut => Prefs.instance.getBool(Prefs.sleepFade);

  String get shortLabel => switch (mode) {
        SleepMode.off => '',
        SleepMode.endOfItem => itemsLeft == 0 ? 'End' : '+$itemsLeft',
        SleepMode.countdown => formatTime(remaining.ceilToDouble()),
      };

  String get endOfItemLabel =>
      itemsLeft == 0 ? 'Sleeping after this video' : 'Stopping after $itemsLeft more episode${itemsLeft == 1 ? '' : 's'}';

  void start(int minutes) {
    mode = SleepMode.countdown;
    chosenMinutes = minutes;
    itemsLeft = 0;
    remaining = minutes * 60.0;
    onTick(remaining);
    _startTicker();
    notifyListeners();
    onStart();
  }

  void startEndOfItem([int more = 0]) {
    _stopTicker();
    mode = SleepMode.endOfItem;
    chosenMinutes = null;
    itemsLeft = more < 0 ? 0 : more;
    remaining = 0;
    onTick(double.infinity);
    notifyListeners();
    onStart();
  }

  void extend(int minutes) {
    if (mode != SleepMode.countdown) return start(minutes);
    remaining += minutes * 60;
    onTick(remaining);
    notifyListeners();
  }

  void cancel() {
    _stopTicker();
    mode = SleepMode.off;
    chosenMinutes = null;
    itemsLeft = 0;
    remaining = 0;
    onTick(double.infinity);
    notifyListeners();
  }

  /// A video ended. True when playback should stop here rather than go on to the next one.
  bool itemEnded() {
    if (mode != SleepMode.endOfItem) return false;
    if (itemsLeft > 0) {
      itemsLeft--;
      notifyListeners();
      return false;
    }
    cancel();
    return true;
  }

  void _startTicker() {
    _stopTicker();
    _ticker = Timer.periodic(tick, (_) => advance(tick.inMilliseconds / 1000));
  }

  /// One step of the countdown. Public so tests can drive it.
  void advance(double seconds) {
    if (mode != SleepMode.countdown || !isCounting()) return;
    remaining = (remaining - seconds).clamp(0, double.infinity).toDouble();
    onTick(remaining);
    if (remaining <= 0) {
      _stopTicker();
      mode = SleepMode.off;
      chosenMinutes = null;
      notifyListeners();
      onFire();
      return;
    }
    notifyListeners();
  }

  void _stopTicker() {
    _ticker?.cancel();
    _ticker = null;
  }

  @override
  void dispose() {
    _stopTicker();
    super.dispose();
  }
}
