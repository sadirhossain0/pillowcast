import 'package:flutter/widgets.dart';

import '../core/platform.dart';
import '../core/prefs.dart';
import '../core/sleep_timer.dart';
import 'activity.dart';
import 'player_controller.dart';

/// Android phones: keeps a video's sound playing with the screen off or another app open, with
/// controls on the lock screen. Mirrors the player into Android's playback service, which runs only
/// while the player is open, and not once the sleep timer has ended playback.
class BackgroundPlayback {
  BackgroundPlayback(this.c) {
    current = this;
    c.addListener(_sync);
    c.sleepTimer.addListener(_sync);
    DevicePlatform.onMediaAction = handle;
    _sync();
  }

  final PlayerController c;
  bool _running = false;
  String? _sent;
  double _sentPosition = 0;
  DateTime _sentAt = DateTime.now();

  static bool get available => DevicePlatform.isAndroid && !DevicePlatform.isTV;
  static bool get enabled => available && Prefs.instance.getBool(Prefs.backgroundPlayback);

  /// Whether to carry on playing when the app goes to the background.
  bool get keepsPlaying => enabled && _running;

  /// The open player's, for tests.
  @visibleForTesting
  static BackgroundPlayback? current;

  /// Android: what going to the background does to the player.
  static void appStateChanged(PlayerController c, BackgroundPlayback? background, AppLifecycleState state) {
    if (!DevicePlatform.isAndroid) return;
    if (state == AppLifecycleState.resumed) {
      c.setVideoOutput(true);
      return;
    }
    if ((state != AppLifecycleState.hidden && state != AppLifecycleState.paused) || c.windows.isPiP) return;
    if (background?.keepsPlaying ?? false) {
      // Screen off or another app: keep the sound going, without the picture.
      c.setVideoOutput(false);
    } else if (state == AppLifecycleState.paused) {
      // A phone put away without picture in picture: stop playing.
      c.pause();
    }
  }

  void dispose() {
    if (current == this) current = null;
    c.removeListener(_sync);
    c.sleepTimer.removeListener(_sync);
    _listenForShake(false);
    if (DevicePlatform.onMediaAction == handle) DevicePlatform.onMediaAction = null;
    _stop();
  }

  bool _listening = false;
  void _listenForShake(bool on) {
    if (on == _listening) return;
    _listening = on;
    DevicePlatform.listenForShake(on);
  }

  void _sync() {
    // Only a countdown can be given more minutes; "when this video ends" can't.
    final counting = c.sleepTimer.mode == SleepMode.countdown;
    _listenForShake(available && counting && c.isPlaying && Prefs.instance.getBool(Prefs.shakeToSnooze));
    if (!enabled || c.item == null || c.pausedBySleepTimer || c.errorMessage != null) return _stop();
    // Between episodes nothing plays, but the phone has to stay awake to start the next one.
    final busy = c.isPlaying || c.isBuffering || c.upNextSecondsLeft != null;
    final key = [c.isPlaying, busy, c.title, c.subtitle, c.duration.round(), counting].join('|');
    // Android moves the lock screen's position along by itself; only a jump needs sending.
    final expected = _sentPosition + (_sent?.startsWith('true') == true ? DateTime.now().difference(_sentAt).inMilliseconds / 1000 : 0);
    if (key == _sent && (c.currentTime - expected).abs() < 3) return;
    _sent = key;
    _sentPosition = c.currentTime;
    _sentAt = DateTime.now();
    _running = true;
    DevicePlatform.updatePlaybackService({
      'title': c.title.isEmpty ? 'Pillowcast' : c.title,
      'subtitle': c.subtitle,
      'playing': c.isPlaying,
      'busy': busy,
      'positionMs': (c.currentTime * 1000).round(),
      'durationMs': (c.duration * 1000).round(),
      'timerActive': counting,
    }).then((ok) {
      if (!ok) {
        _running = false;
        _sent = null;
      }
    });
  }

  void _stop() {
    if (!_running) return;
    _running = false;
    _sent = null;
    DevicePlatform.stopPlaybackService();
  }

  /// A lock screen or notification button, or a shake. All of them mean you're awake.
  void handle(String action) {
    Activity.note();
    switch (action) {
      case 'play':
        c.play();
      case 'pause':
        c.pause();
      case 'back':
        c.skip(-10);
      case 'forward':
        c.skip(30);
      case 'snooze' || 'shake':
        c.snooze();
      default:
        if (action.startsWith('seek:')) {
          final ms = int.tryParse(action.substring(5));
          if (ms != null) c.seek(ms / 1000);
        }
    }
  }
}
