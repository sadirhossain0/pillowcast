import '../core/platform.dart';

/// The last time anyone touched Pillowcast: a key, a click, a tap, a TV remote. Combined with the
/// computer's own idle time where the system reports it (Windows).
class Activity {
  static DateTime lastInput = DateTime.now();

  static void note() => lastInput = DateTime.now();

  /// Seconds since the last input anywhere we can see.
  static double get idleSeconds {
    final inApp = DateTime.now().difference(lastInput).inMilliseconds / 1000;
    final system = DevicePlatform.systemIdleSeconds();
    return system == null ? inApp : (system < inApp ? system : inApp);
  }
}
