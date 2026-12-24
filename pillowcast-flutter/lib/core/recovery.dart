import 'dart:async';
import 'dart:math';

/// When to try again after losing a stream, and when to give up. After waking from sleep the network
/// can take a while to come back, so one try isn't enough.
class Recovery {
  static const limit = Duration(minutes: 3);
  static const _delays = [0, 2, 4, 8, 15];

  DateTime? _ends;
  DateTime? _recoveredAt;
  int _attempts = 0;
  int _opened = 0;

  bool get isActive => _ends != null;

  /// How long to wait before the next try, or null once it has gone on for too long.
  Duration? next(DateTime now) {
    final ends = _ends;
    if (ends == null) {
      // Lost again right after coming back: carry on counting, so it isn't opened over and over.
      final recovered = _recoveredAt;
      if (recovered == null || now.difference(recovered) > const Duration(seconds: 30)) _attempts = _opened = 0;
      _ends = now.add(limit);
    } else if (now.isAfter(ends)) {
      stop();
      return null;
    }
    return Duration(seconds: _delays[min(_attempts++, _delays.length - 1)]);
  }

  /// Call when opening the stream again. True once the server has answered several times and it still doesn't
  /// play, so it's the file. Tries while the server was away say nothing about that.
  bool openedInVain() => ++_opened > 3;

  void recovered(DateTime now) {
    _ends = null;
    _recoveredAt = now;
  }

  void stop() {
    _ends = null;
    _recoveredAt = null;
    _attempts = _opened = 0;
  }
}

/// A dropped connection can look like the end of the video. Real ends come near the end; [lastEarlyEnd] is
/// where the stream last stopped early, as a file that stops twice in the same place really is that short.
bool endedEarly({required double position, required double duration, double? lastEarlyEnd}) {
  if (duration <= 0 || duration - position <= max(15, duration * 0.02)) return false;
  return lastEarlyEnd == null || (position - lastEarlyEnd).abs() >= 5;
}

/// Notices that the computer was asleep: the clock has jumped since the last look.
class SleepWatch {
  SleepWatch(this.onWake) {
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => look(DateTime.now()));
  }

  static const gap = Duration(seconds: 30);
  final void Function() onWake;
  late final Timer _timer;
  DateTime? _last;

  void look(DateTime now) {
    final last = _last;
    _last = now;
    if (last != null && now.difference(last) > gap) onWake();
  }

  void dispose() => _timer.cancel();
}
