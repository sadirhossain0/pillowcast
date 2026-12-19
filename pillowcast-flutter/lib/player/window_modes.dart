// window_manager's 0.5-style API: still supported, and the same on Windows and Linux.
// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Alignment;
import 'package:flutter/services.dart';
import 'package:window_manager/legacy.dart';

import '../core/platform.dart';
import '../core/prefs.dart';

/// How the player's window behaves: full screen, keep on top, the mini player (a small see-through,
/// click-through window in the corner on computers), and picture in picture on Android.
class WindowModes extends ChangeNotifier with WindowListener {
  WindowModes() {
    if (DevicePlatform.isDesktop && _desktopReady) windowManager.addListener(this);
    if (DevicePlatform.isAndroid) DevicePlatform.pipMode.addListener(_pipChanged);
  }

  /// False in widget tests, where there is no real window.
  static bool _desktopReady = false;
  static Future<void> initDesktop() async {
    if (!DevicePlatform.isDesktop) return;
    try {
      await windowManager.ensureInitialized();
      _desktopReady = true;
    } catch (_) {}
  }

  static const miniOpacities = [1.0, 0.85, 0.7, 0.55, 0.4];

  bool isFullScreen = false;
  bool isMiniPlayer = false;
  bool isClickThrough = false;
  bool get isPiP => DevicePlatform.pipMode.value;
  bool keepOnTop = Prefs.instance.getBool(Prefs.keepOnTop);
  double miniOpacity = Prefs.instance.getDouble(Prefs.miniOpacity);
  bool get canKeepOnTop => DevicePlatform.isDesktop && _desktopReady;
  bool get hasMiniPlayer => DevicePlatform.isDesktop && _desktopReady;

  Rect? _frameBeforeMini;
  bool _wasFullScreenBeforeMini = false;
  /// Shown over the video by the player screen.
  void Function(String)? onMessage;

  void _pipChanged() => notifyListeners();

  /// Called when the player screen appears.
  Future<void> enterPlayer() async {
    if (DevicePlatform.isAndroid) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
    if (canKeepOnTop && keepOnTop) await windowManager.setAlwaysOnTop(true);
  }

  /// Called when the player closes: everything goes back to how the browsing screens want it.
  Future<void> leavePlayer() async {
    if (DevicePlatform.isAndroid) {
      await DevicePlatform.setAutoPip(false, 16, 9);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    if (!_desktopReady || !DevicePlatform.isDesktop) return;
    if (isMiniPlayer) await exitMiniPlayer();
    if (isFullScreen) await toggleFullScreen();
    await windowManager.setAlwaysOnTop(false);
  }

  void playingChanged(bool playing, (int, int) aspect) {
    if (DevicePlatform.isAndroid) {
      DevicePlatform.setAutoPip(playing && Prefs.instance.getBool(Prefs.autoPiP), aspect.$1, aspect.$2);
    }
  }

  // MARK: Full screen

  Future<void> toggleFullScreen() async {
    if (isMiniPlayer) return exitMiniPlayer();
    if (!DevicePlatform.isDesktop || !_desktopReady) return;
    isFullScreen = !isFullScreen;
    await windowManager.setFullScreen(isFullScreen);
    notifyListeners();
  }

  Future<void> exitFullScreen() async {
    if (isMiniPlayer) return exitMiniPlayer();
    if (isFullScreen) await toggleFullScreen();
  }

  // MARK: Keep on top

  Future<void> toggleKeepOnTop() async {
    if (!canKeepOnTop) return;
    keepOnTop = !keepOnTop;
    Prefs.instance.setBool(Prefs.keepOnTop, keepOnTop);
    if (!isMiniPlayer) await windowManager.setAlwaysOnTop(keepOnTop);
    onMessage?.call(keepOnTop ? 'Keep on Top is on' : 'Keep on Top is off');
    notifyListeners();
  }

  // MARK: Mini player

  Future<void> toggleMiniPlayer((int, int) aspect) => isMiniPlayer ? exitMiniPlayer() : enterMiniPlayer(aspect);

  /// Shrinks the window into a small player that floats above other windows, in the screen's corner.
  Future<void> enterMiniPlayer((int, int) aspect) async {
    if (!hasMiniPlayer || isMiniPlayer) return;
    _wasFullScreenBeforeMini = isFullScreen;
    if (isFullScreen) {
      isFullScreen = false;
      await windowManager.setFullScreen(false);
      await Future.delayed(const Duration(milliseconds: 400));
    }
    _frameBeforeMini = await windowManager.getBounds();
    isMiniPlayer = true;
    notifyListeners();
    // Let the player drop its larger layout before the window shrinks.
    await Future.delayed(const Duration(milliseconds: 50));
    final ratio = aspect.$2 / (aspect.$1 == 0 ? 16 : aspect.$1);
    await windowManager.setMinimumSize(const Size(240, 135));
    await windowManager.setTitleBarStyle(TitleBarStyle.hidden, windowButtonVisibility: false);
    await windowManager.setSize(Size(400, (400 * ratio).roundToDouble()));
    await windowManager.setAlignment(Alignment.bottomRight);
    await windowManager.setAlwaysOnTop(true);
    await windowManager.setOpacity(miniOpacity);
  }

  Future<void> exitMiniPlayer() async {
    if (!isMiniPlayer) return;
    await setClickThrough(false);
    await windowManager.setOpacity(1);
    await windowManager.setAlwaysOnTop(keepOnTop);
    await windowManager.setTitleBarStyle(TitleBarStyle.normal);
    // Grow the window first, then switch the layout back, so the larger layout never squeezes into the small window.
    final frame = _frameBeforeMini;
    if (frame != null) await windowManager.setBounds(frame);
    _frameBeforeMini = null;
    await windowManager.setMinimumSize(const Size(480, 300));
    isMiniPlayer = false;
    if (_wasFullScreenBeforeMini) {
      isFullScreen = true;
      await windowManager.setFullScreen(true);
    }
    notifyListeners();
  }

  Future<void> setMiniOpacity(double value) async {
    miniOpacity = value;
    Prefs.instance.setDouble(Prefs.miniOpacity, value);
    if (isMiniPlayer) await windowManager.setOpacity(value);
    notifyListeners();
  }

  /// The mini player lets clicks through to the windows below it. Clicking Pillowcast in the taskbar
  /// (which focuses it) or pressing Ctrl+Shift+L undoes it.
  Future<void> setClickThrough(bool on) async {
    if (on == isClickThrough || (on && !isMiniPlayer)) return;
    isClickThrough = on;
    await windowManager.setIgnoreMouseEvents(on);
    if (on && miniOpacity > 0.85) await setMiniOpacity(0.7);
    if (on) {
      onMessage?.call('Clicks go through to the windows below. Press Ctrl+Shift+L or click Pillowcast in the taskbar to undo.');
    }
    notifyListeners();
  }

  @override
  void onWindowFocus() {
    // Clicking the taskbar button brings the window to the front: clicks work again.
    if (isClickThrough) {
      Timer(const Duration(milliseconds: 600), () => setClickThrough(false));
    }
  }

  @override
  void onWindowEnterFullScreen() {
    isFullScreen = true;
    notifyListeners();
  }

  @override
  void onWindowLeaveFullScreen() {
    isFullScreen = false;
    notifyListeners();
  }

  // MARK: Picture in picture (Android)

  Future<bool> enterPiP((int, int) aspect) => DevicePlatform.enterPip(aspect.$1, aspect.$2);

  @override
  void dispose() {
    if (DevicePlatform.isDesktop && _desktopReady) windowManager.removeListener(this);
    if (DevicePlatform.isAndroid) DevicePlatform.pipMode.removeListener(_pipChanged);
    super.dispose();
  }
}
