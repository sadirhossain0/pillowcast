import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// What kind of device this is, which changes the layout and how sign-in works.
enum DeviceKind { desktop, phone, tv }

/// Platform features that differ between Windows, Android, Android TV and Linux.
class DevicePlatform {
  static const _channel = MethodChannel('app.pillowcast/platform');
  static DeviceKind kind = DeviceKind.desktop;

  /// Android: picture in picture started or ended.
  static final pipMode = ValueNotifier<bool>(false);
  /// Android: the user pressed Home while a video played (picture in picture may follow).
  static VoidCallback? onUserLeaveHint;
  /// Android: a button on the lock screen or the playback notification (play, pause, back, forward,
  /// snooze, or `seek:` and milliseconds), or a shake of the phone (shake).
  static void Function(String action)? onMediaAction;

  static bool get isAndroid => !kIsWeb && Platform.isAndroid;
  static bool get isWindows => !kIsWeb && Platform.isWindows;
  static bool get isLinux => !kIsWeb && Platform.isLinux;
  static bool get isDesktop => isWindows || isLinux || (!kIsWeb && Platform.isMacOS);
  static bool get isTV => kind == DeviceKind.tv;

  static Future<void> init() async {
    if (isAndroid) {
      _channel.setMethodCallHandler((call) async {
        switch (call.method) {
          case 'pipChanged':
            pipMode.value = call.arguments == true;
          case 'userLeaveHint':
            onUserLeaveHint?.call();
          case 'mediaAction':
            if (call.arguments is String) onMediaAction?.call(call.arguments as String);
        }
      });
      try {
        final tv = await _channel.invokeMethod<bool>('isTV') ?? false;
        kind = tv ? DeviceKind.tv : DeviceKind.phone;
      } catch (_) {
        kind = DeviceKind.phone;
      }
    } else {
      kind = DeviceKind.desktop;
    }
    if (const bool.fromEnvironment('PILLOWCAST_TV')) kind = DeviceKind.tv;
  }

  // MARK: Picture in picture (Android)

  static Future<bool> get pipSupported async {
    if (!isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('pipSupported') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> enterPip(int width, int height) async {
    if (!isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('enterPip', {'width': width, 'height': height}) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Lets Android move playback into picture in picture when the user leaves the app.
  static Future<void> setAutoPip(bool enabled, int width, int height) async {
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod('setAutoPip', {'enabled': enabled, 'width': width, 'height': height});
    } catch (_) {}
  }

  // MARK: Playing with the screen off (Android)

  /// Starts or updates the playback service and its lock screen controls. False when Android refused.
  static Future<bool> updatePlaybackService(Map<String, Object?> state) async {
    if (!isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('playbackUpdate', state) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> stopPlaybackService() async {
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod('playbackStop');
    } catch (_) {}
  }

  /// Reports shakes as the media action `shake`, until turned off.
  static Future<void> listenForShake(bool on) async {
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod('listenForShake', on);
    } catch (_) {}
  }

  static Future<bool> get playbackServiceRunning async {
    if (!isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('playbackRunning') ?? false;
    } catch (_) {
      return false;
    }
  }

  // MARK: Idle time

  /// Seconds since the last keyboard or mouse input anywhere on the computer, where the system says;
  /// null elsewhere (then only input inside Pillowcast counts).
  static double? systemIdleSeconds() {
    if (isWindows) return _WindowsIdle.seconds();
    return null;
  }

  // MARK: Power

  static Future<void> turnOffDisplay() async {
    if (isWindows) {
      _WindowsPower.monitorOff();
    } else if (isLinux) {
      try {
        await Process.run('xset', ['dpms', 'force', 'off']);
      } catch (_) {}
    }
    // Android: playback is paused and the screen lock is released, so the screen turns off on its own.
  }

  static Future<void> sleepDevice() async {
    if (isWindows) {
      _WindowsPower.suspend();
    } else if (isLinux) {
      try {
        await Process.run('systemctl', ['suspend']);
      } catch (_) {}
    }
  }

  static bool get canSleepDevice => isWindows || isLinux;

  // MARK: Links

  /// Windows: registers pillowcast:// for the current user, pointing at this copy of the app.
  static Future<void> registerLinkScheme() async {
    if (!isWindows) return;
    final exe = Platform.resolvedExecutable;
    const root = r'HKCU\Software\Classes\pillowcast';
    Future<void> reg(List<String> args) async {
      try {
        await Process.run('reg', ['add', ...args, '/f']);
      } catch (_) {}
    }

    await reg([root, '/ve', '/d', 'URL:Pillowcast']);
    await reg([root, '/v', 'URL Protocol', '/d', '']);
    await reg(['$root\\DefaultIcon', '/ve', '/d', '"$exe",0']);
    await reg(['$root\\shell\\open\\command', '/ve', '/d', '"$exe" "%1"']);
  }
}

final class _LastInputInfo extends ffi.Struct {
  @ffi.Uint32()
  external int cbSize;
  @ffi.Uint32()
  external int dwTime;
}

class _WindowsIdle {
  static final _user32 = ffi.DynamicLibrary.open('user32.dll');
  static final _kernel32 = ffi.DynamicLibrary.open('kernel32.dll');
  static final _getLastInputInfo = _user32
      .lookupFunction<ffi.Int32 Function(ffi.Pointer<_LastInputInfo>), int Function(ffi.Pointer<_LastInputInfo>)>(
          'GetLastInputInfo');
  static final _getTickCount = _kernel32.lookupFunction<ffi.Uint32 Function(), int Function()>('GetTickCount');

  static double? seconds() {
    try {
      final info = calloc<_LastInputInfo>();
      try {
        info.ref.cbSize = ffi.sizeOf<_LastInputInfo>();
        if (_getLastInputInfo(info) == 0) return null;
        final elapsed = (_getTickCount() - info.ref.dwTime) & 0xFFFFFFFF;
        return elapsed / 1000;
      } finally {
        calloc.free(info);
      }
    } catch (_) {
      return null;
    }
  }
}

class _WindowsPower {
  static void monitorOff() {
    try {
      final user32 = ffi.DynamicLibrary.open('user32.dll');
      final post = user32.lookupFunction<ffi.Int32 Function(ffi.IntPtr, ffi.Uint32, ffi.UintPtr, ffi.IntPtr),
          int Function(int, int, int, int)>('PostMessageW');
      const hwndBroadcast = 0xFFFF, wmSysCommand = 0x0112, scMonitorPower = 0xF170;
      post(hwndBroadcast, wmSysCommand, scMonitorPower, 2);
    } catch (_) {}
  }

  static void suspend() {
    try {
      final powrprof = ffi.DynamicLibrary.open('powrprof.dll');
      final setSuspendState = powrprof.lookupFunction<ffi.Uint8 Function(ffi.Uint8, ffi.Uint8, ffi.Uint8),
          int Function(int, int, int)>('SetSuspendState');
      setSuspendState(0, 0, 0);
    } catch (_) {}
  }
}
