import 'dart:async';

import 'package:flutter/gestures.dart' show kDoubleTapSlop, kDoubleTapTimeout;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' show SubtitleTrack;
import 'package:media_kit_video/media_kit_video.dart';
import 'package:provider/provider.dart';

import '../core/links.dart';
import '../core/platform.dart';
import '../core/plex_models.dart';
import '../core/prefs.dart';
import '../core/sleep_timer.dart';
import '../state/app_model.dart';
import '../ui/theme.dart';
import 'activity.dart';
import 'background_playback.dart';
import 'player_controller.dart';

/// Full-window video with Pillowcast's own controls.
class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key, required this.request});
  static const routeName = 'player';
  final PlayRequest request;
  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

/// `--dart-define=PILLOWCAST_ANDROID_VO=mediacodec_embed` (CI's Android emulators).
const _androidVO = String.fromEnvironment('PILLOWCAST_ANDROID_VO');

class _PlayerScreenState extends State<PlayerScreen> with WidgetsBindingObserver {
  late final PlayerController c;
  late final VideoController video;
  final _focus = FocusNode(debugLabel: 'player');
  bool showControls = true;
  bool _menuOpen = false;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    c = PlayerController(context.read<AppModel>());
    video = VideoController(
      c.player,
      // Off for computers whose graphics driver can't show video (some virtual machines).
      configuration: _androidVO.isEmpty
          ? VideoControllerConfiguration(enableHardwareAcceleration: Prefs.instance.getBool(Prefs.hardwareVideo))
          // Android's own decoder drawing straight to the screen, for emulators without OpenGL for mpv.
          : const VideoControllerConfiguration(vo: _androidVO, hwdec: 'mediacodec'),
    );
    c.windows.onMessage = c.flash;
    c.addListener(_changed);
    c.windows.addListener(_changed);
    WidgetsBinding.instance.addObserver(this);
    c.windows.enterPlayer();
    c.load(widget.request);
    if (BackgroundPlayback.available) background = BackgroundPlayback(c);
    _scheduleHide();
  }

  BackgroundPlayback? background;

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hideTimer?.cancel();
    background?.dispose();
    c.removeListener(_changed);
    c.windows.removeListener(_changed);
    c.shutdown().whenComplete(c.dispose);
    _focus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => BackgroundPlayback.appStateChanged(c, background, state);

  bool _wasPlaying = false;
  void _changed() {
    if (!mounted) return;
    // Show the controls when playback stops, so it's clear what happened.
    if (_wasPlaying && !c.isPlaying) _show();
    _wasPlaying = c.isPlaying;
    setState(() {});
  }

  void _show() {
    Activity.note();
    if (!showControls) setState(() => showControls = true);
    _scheduleHide();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && c.isPlaying && !_menuOpen && !c.isScrubbing) setState(() => showControls = false);
    });
  }

  Future<T?> _menu<T>(Future<T?> Function() open) async {
    _menuOpen = true;
    _show();
    try {
      return await open();
    } finally {
      _menuOpen = false;
      _scheduleHide();
      _focus.requestFocus();
    }
  }

  // MARK: Keys: keyboard, TV remote, media keys

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    c.noteActivity();
    final k = e.logicalKey;
    final hw = HardwareKeyboard.instance;
    final ctrl = hw.isControlPressed || hw.isMetaPressed, shift = hw.isShiftPressed;
    final controlsHidden = !showControls;

    // Media keys work everywhere.
    if (k == LogicalKeyboardKey.mediaPlayPause) return _done(c.togglePlayPause);
    if (k == LogicalKeyboardKey.mediaPlay) return _done(c.play);
    if (k == LogicalKeyboardKey.mediaPause || k == LogicalKeyboardKey.mediaStop) return _done(c.pause);
    if (k == LogicalKeyboardKey.mediaFastForward) return _done(() => c.skip(30));
    if (k == LogicalKeyboardKey.mediaRewind) return _done(() => c.skip(-10));
    if (k == LogicalKeyboardKey.mediaTrackNext) return _done(c.playNext);

    if (ctrl && shift) {
      if (k == LogicalKeyboardKey.keyM) return _done(() => c.windows.toggleMiniPlayer(_aspect));
      if (k == LogicalKeyboardKey.keyT) return _done(c.windows.toggleKeepOnTop);
      if (k == LogicalKeyboardKey.keyL) return _done(() => c.windows.setClickThrough(!c.windows.isClickThrough));
      if (k == LogicalKeyboardKey.keyP) return _done(c.togglePrivate);
      return KeyEventResult.ignored;
    }
    if (ctrl && k == LogicalKeyboardKey.arrowRight) return _done(c.playNext);

    if (e.character == '?' && !DevicePlatform.isTV) return _done(_openShortcuts);

    // A TV remote: with the controls hidden, the arrows seek and OK plays or pauses.
    final isSelect = k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.gameButtonA;
    if (DevicePlatform.isTV && controlsHidden) {
      if (isSelect) {
        return _done(() {
          c.togglePlayPause();
          _show();
        });
      }
      if (k == LogicalKeyboardKey.arrowLeft) return _done(() => c.skip(-10));
      if (k == LogicalKeyboardKey.arrowRight) return _done(() => c.skip(30));
      if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown) return _done(_show);
    }
    if (DevicePlatform.isTV && !controlsHidden) {
      _show();
      return KeyEventResult.ignored;
    }

    if (k == LogicalKeyboardKey.space || k == LogicalKeyboardKey.keyK) return _done(c.togglePlayPause);
    if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.keyJ) return _done(() => c.skip(-10));
    if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.keyL) return _done(() => c.skip(30));
    if (k == LogicalKeyboardKey.arrowUp) return _done(() => c.changeVolume(0.1));
    if (k == LogicalKeyboardKey.arrowDown) return _done(() => c.changeVolume(-0.1));
    if (k == LogicalKeyboardKey.keyM) return _done(c.toggleMute);
    if (k == LogicalKeyboardKey.keyF) return _done(c.windows.toggleFullScreen);
    if (k == LogicalKeyboardKey.keyS) return _done(c.skipMarker);
    if (k == LogicalKeyboardKey.keyN) return _done(c.playNext);
    if (k == LogicalKeyboardKey.bracketRight) return _done(() => c.changeSpeed(1));
    if (k == LogicalKeyboardKey.bracketLeft) return _done(() => c.changeSpeed(-1));
    if (k == LogicalKeyboardKey.backslash) return _done(() => c.setSpeed(1));
    if (k == LogicalKeyboardKey.keyT) return _done(_openSleepMenu);
    if (k == LogicalKeyboardKey.keyD) return _done(c.toggleScreenDimmed);
    if (k == LogicalKeyboardKey.keyZ) return _done(c.snooze);
    if (k == LogicalKeyboardKey.escape) {
      if (c.windows.isMiniPlayer || c.windows.isFullScreen) return _done(c.windows.exitFullScreen);
      return _done(() => Navigator.of(context).maybePop());
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _done(void Function() f) {
    f();
    _show();
    return KeyEventResult.handled;
  }

  (int, int) get _aspect {
    final w = c.player.state.width ?? 16, h = c.player.state.height ?? 9;
    return (w <= 0 ? 16 : w, h <= 0 ? 9 : h);
  }

  // MARK: Layout

  @override
  Widget build(BuildContext context) {
    final pip = c.windows.isPiP;
    final mini = c.windows.isMiniPlayer;
    return PopScope(
      canPop: !(DevicePlatform.isTV && showControls && c.isPlaying),
      onPopInvokedWithResult: (didPop, _) {
        // On a TV, Back first hides the controls; a second Back leaves the player.
        if (!didPop) setState(() => showControls = false);
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _onKey,
          child: MouseRegion(
            cursor: showControls || !c.isPlaying ? SystemMouseCursors.basic : SystemMouseCursors.none,
            onHover: (_) => _show(),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: _tapped,
              child: Stack(fit: StackFit.expand, children: [
                Video(
                  controller: video,
                  controls: NoVideoControls,
                  wakelock: false,
                  pauseUponEnteringBackgroundMode: false,
                  subtitleViewConfiguration: SubtitleViewConfiguration(
                    style: subtitleStyle(mini: mini),
                    padding: EdgeInsets.fromLTRB(24, 0, 24, showControls && !mini ? 120 : 36),
                  ),
                ),
                _BedtimeTint(level: c.bedtimeLevel),
                // Dim Screen: the picture goes dark while the sound plays on.
                IgnorePointer(
                  child: AnimatedOpacity(
                    opacity: c.isScreenDimmed ? 1 : 0,
                    duration: const Duration(milliseconds: 600),
                    child: const ColoredBox(color: Colors.black),
                  ),
                ),
                if (c.isBuffering && c.errorMessage == null)
                  const Center(child: SizedBox(width: 44, height: 44, child: CircularProgressIndicator(strokeWidth: 3, color: Colors.white70))),
                if (!pip) ...[
                  _fade(showControls || !c.isPlaying, mini ? _MiniControls(c: c, aspect: _aspect) : _Controls(c: c, state: this)),
                  if (!mini) _SkipMarker(c: c, raised: showControls),
                  if (!mini && c.upNextSecondsLeft != null && c.nextItem != null) _UpNext(c: c),
                  if (c.stillWatchingLeft != null)
                    _StillWatching(c: c, compact: mini)
                  else if (c.sleepTimer.mode == SleepMode.countdown && c.sleepTimer.remaining <= SleepTimer.fadeDuration)
                    _FadingBanner(c: c, compact: mini),
                  if (c.pausedBySleepTimer && !mini) _SleptCard(c: c),
                  if (c.toast != null) _Toast(text: c.toast!, compact: mini),
                  if (c.errorMessage != null) _ErrorCard(message: c.errorMessage!, onRetry: c.item == null ? null : c.retry),
                ],
              ]),
            ),
          ),
        ),
      ),
    );
  }

  DateTime _lastTap = DateTime.fromMillisecondsSinceEpoch(0);
  Offset _lastTapAt = Offset.zero;
  bool _lastTapToggled = false;

  /// Taps on the picture. A double tap is spotted here, not with onDoubleTap: that makes every button in
  /// the player wait to see whether a second tap follows.
  void _tapped(TapUpDetails d) {
    c.noteActivity();
    final now = DateTime.now();
    final isDouble = now.difference(_lastTap) < kDoubleTapTimeout && (d.localPosition - _lastTapAt).distance < kDoubleTapSlop;
    _lastTap = isDouble ? DateTime.fromMillisecondsSinceEpoch(0) : now;
    _lastTapAt = d.localPosition;
    if (isDouble) {
      if (!DevicePlatform.isDesktop) return _doubleTapSeek(d.localPosition);
      // The first click paused or played: put that back.
      if (_lastTapToggled) c.togglePlayPause();
      c.windows.toggleFullScreen();
      return;
    }
    _lastTapToggled = DevicePlatform.isDesktop && showControls;
    if (showControls && c.isPlaying && !DevicePlatform.isDesktop) {
      setState(() => showControls = false);
      return;
    }
    if (_lastTapToggled) c.togglePlayPause();
    _show();
  }

  void _doubleTapSeek(Offset at) {
    final w = MediaQuery.sizeOf(context).width;
    if (at.dx < w / 3) {
      c.skip(-10);
      c.flash('−10 seconds');
    } else if (at.dx > w * 2 / 3) {
      c.skip(30);
      c.flash('+30 seconds');
    } else {
      c.togglePlayPause();
    }
  }

  Widget _fade(bool visible, Widget child) => IgnorePointer(
        ignoring: !visible,
        child: AnimatedOpacity(opacity: visible ? 1 : 0, duration: AppTheme.medium, curve: Curves.easeOut, child: child),
      );

  // MARK: Menus

  Future<void> _openSleepMenu() => _menu(() => showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        builder: (_) => _SleepSheet(c: c),
      ));

  Future<void> _openShortcuts() => _menu(() => showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        builder: (_) => const _ShortcutsSheet(),
      ));

  Future<void> _openTracks() => _menu(() => showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        builder: (_) => _TrackSheet(c: c),
      ));

  Future<void> _openMore() => _menu(() => showModalBottomSheet(
        context: context,
        builder: (_) => _MoreSheet(c: c, aspect: _aspect),
      ));
}

/// The bedtime look: multiplying by a warm grey dims the picture and takes the blue out of it.
class _BedtimeTint extends StatelessWidget {
  const _BedtimeTint({required this.level});
  final double level;
  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: level),
          duration: const Duration(milliseconds: 800),
          builder: (_, l, _) => l <= 0.001
              ? const SizedBox.shrink()
              : DecoratedBox(
                  decoration: BoxDecoration(
                    color: Color.from(alpha: 1, red: 1 - 0.40 * l, green: 1 - 0.62 * l, blue: 1 - 0.80 * l),
                    backgroundBlendMode: BlendMode.multiply,
                  ),
                ),
        ),
      );
}

// MARK: - Controls

class _Controls extends StatelessWidget {
  const _Controls({required this.c, required this.state});
  final PlayerController c;
  final _PlayerScreenState state;

  @override
  Widget build(BuildContext context) {
    final phone = DevicePlatform.isAndroid && !DevicePlatform.isTV && MediaQuery.sizeOf(context).shortestSide < 600;
    final timer = c.sleepTimer;
    return Stack(fit: StackFit.expand, children: [
      const IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xB3000000), Color(0x00000000), Color(0x00000000), Color(0xD9000000)],
              stops: [0, 0.22, 0.6, 1],
            ),
          ),
        ),
      ),
      SafeArea(
        child: Column(children: [
          // Top: back, title, private and sleep-timer badges.
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 16, 0),
            child: Row(children: [
              IconButton(
                tooltip: 'Back',
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(c.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  if (c.subtitle.isNotEmpty)
                    Text(c.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppTheme.subtle)),
                ]),
              ),
              if (c.isSleepMix) _Badge(icon: c.mixLabel == 'Shuffle' ? Icons.shuffle_rounded : Icons.bedtime, text: c.mixLabel),
              if (c.isPrivate) const _Badge(icon: Icons.visibility_off, text: 'Private'),
              if (timer.isActive)
                _Badge(
                  icon: Icons.nights_stay,
                  text: timer.mode == SleepMode.countdown ? timer.shortLabel : timer.endOfItemLabel,
                  onTap: state._openSleepMenu,
                ),
            ]),
          ),
          const Spacer(),
          if (phone)
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              _RoundButton(icon: Icons.replay_10_rounded, size: 34, onTap: () => c.skip(-10)),
              const SizedBox(width: 36),
              _RoundButton(icon: c.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 58, onTap: c.togglePlayPause),
              const SizedBox(width: 36),
              _RoundButton(icon: Icons.forward_30_rounded, size: 34, onTap: () => c.skip(30)),
            ]),
          const Spacer(),
          // Bottom: the scrubber, then the buttons.
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: _Scrubber(c: c, onActive: state._show),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            child: FocusTraversalGroup(
              child: Row(children: [
                if (!phone) ...[
                  _IconBtn(
                    autofocus: DevicePlatform.isTV,
                    tooltip: c.isPlaying ? 'Pause (Space)' : 'Play (Space)',
                    icon: c.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    size: 32,
                    onTap: c.togglePlayPause,
                  ),
                  _IconBtn(tooltip: 'Back 10 seconds (←)', icon: Icons.replay_10_rounded, onTap: () => c.skip(-10)),
                  _IconBtn(tooltip: 'Forward 30 seconds (→)', icon: Icons.forward_30_rounded, onTap: () => c.skip(30)),
                ],
                if (c.nextItem != null) _IconBtn(tooltip: 'Next episode (N)', icon: Icons.skip_next_rounded, onTap: c.playNext),
                const SizedBox(width: 8),
                Text('${formatTime(c.currentTime)} / ${formatTime(c.duration)}', style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
                const Spacer(),
                if (DevicePlatform.isDesktop) _Volume(c: c),
                _SpeedButton(c: c, state: state),
                _IconBtn(tooltip: 'Audio & subtitles', icon: Icons.subtitles_outlined, onTap: state._openTracks),
                _IconBtn(
                  tooltip: 'Sleep timer (T)',
                  icon: timer.isActive ? Icons.nights_stay : Icons.nights_stay_outlined,
                  color: timer.isActive ? AppTheme.accent : null,
                  onTap: state._openSleepMenu,
                ),
                if (c.windows.hasMiniPlayer)
                  _IconBtn(tooltip: 'Mini player (Ctrl+Shift+M)', icon: Icons.picture_in_picture_alt_rounded, onTap: () => c.windows.enterMiniPlayer(state._aspect)),
                if (DevicePlatform.isAndroid && !DevicePlatform.isTV)
                  _IconBtn(tooltip: 'Picture in picture', icon: Icons.picture_in_picture_alt_rounded, onTap: () => c.windows.enterPiP(state._aspect)),
                _IconBtn(tooltip: 'More', icon: Icons.more_horiz_rounded, onTap: state._openMore),
                if (DevicePlatform.isDesktop)
                  _IconBtn(
                    tooltip: 'Full screen (F)',
                    icon: c.windows.isFullScreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
                    onTap: c.windows.toggleFullScreen,
                  ),
              ]),
            ),
          ),
        ]),
      ),
    ]);
  }
}

/// The mini player: just enough to play, pause and go back to the full window.
class _MiniControls extends StatelessWidget {
  const _MiniControls({required this.c, required this.aspect});
  final PlayerController c;
  final (int, int) aspect;
  @override
  Widget build(BuildContext context) => Stack(fit: StackFit.expand, children: [
        const IgnorePointer(child: ColoredBox(color: Color(0x66000000))),
        Center(
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            _IconBtn(tooltip: 'Back 10 seconds', icon: Icons.replay_10_rounded, onTap: () => c.skip(-10)),
            _IconBtn(tooltip: 'Play or pause', icon: c.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 34, onTap: c.togglePlayPause),
            _IconBtn(tooltip: 'Forward 30 seconds', icon: Icons.forward_30_rounded, onTap: () => c.skip(30)),
          ]),
        ),
        Positioned(
          top: 2,
          right: 2,
          child: Row(children: [
            _IconBtn(tooltip: 'Click-through (Ctrl+Shift+L)', icon: Icons.touch_app_outlined, size: 18, onTap: () => c.windows.setClickThrough(true)),
            _IconBtn(tooltip: 'Back to the full player', icon: Icons.open_in_full_rounded, size: 18, onTap: c.windows.exitMiniPlayer),
          ]),
        ),
        Positioned(left: 0, right: 0, bottom: 0, child: LinearProgressIndicator(value: c.duration > 0 ? (c.currentTime / c.duration).clamp(0, 1) : 0, minHeight: 3, color: AppTheme.accent, backgroundColor: const Color(0x33FFFFFF))),
        if (c.sleepTimer.isActive)
          Positioned(left: 8, top: 6, child: Text('☾ ${c.sleepTimer.shortLabel}', style: const TextStyle(fontSize: 12, color: AppTheme.accent))),
      ]);
}

class _Badge extends StatelessWidget {
  const _Badge({required this.icon, required this.text, this.onTap});
  final IconData icon;
  final String text;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(left: 8),
        child: Material(
          color: const Color(0x33FFFFFF),
          borderRadius: BorderRadius.circular(20),
          child: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, size: 15, color: AppTheme.accent),
                const SizedBox(width: 6),
                Text(text, style: const TextStyle(fontSize: 13, fontFeatures: [FontFeature.tabularFigures()])),
              ]),
            ),
          ),
        ),
      );
}

/// A button that springs when pressed and glows when a remote focuses it.
/// The player's keys at a glance (?).
class _ShortcutsSheet extends StatelessWidget {
  const _ShortcutsSheet();

  static const groups = [
    ('Playing', [
      ('Space or K', 'Play or pause'),
      ('← / →  or  J / L', 'Back 10 seconds / forward 30 seconds'),
      ('Ctrl+→ or N', 'Next episode'),
      ('S', 'Skip the intro or credits'),
      ('[ / ] / \\', 'Slower / faster / normal speed'),
      ('↑ / ↓ / M', 'Volume up / down / mute'),
    ]),
    ('Bedtime', [
      ('T', 'Sleep timer'),
      ('Z', 'Snooze: 15 more minutes on the sleep timer'),
      ('D', 'Dim the screen; the sound plays on'),
      ('Ctrl+Shift+P', 'Private viewing'),
    ]),
    ('Window', [
      ('F / Esc', 'Full screen / leave it'),
      ('Ctrl+Shift+M', 'Mini player'),
      ('Ctrl+Shift+T', 'Keep on top'),
      ('Ctrl+Shift+L', 'Click-through mini player'),
      ('?', 'This list'),
    ]),
  ];

  @override
  Widget build(BuildContext context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Keyboard shortcuts', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
            for (final (title, rows) in groups) ...[
              const SizedBox(height: 16),
              Text(title.toUpperCase(),
                  style: const TextStyle(color: AppTheme.accent, fontWeight: FontWeight.w700, letterSpacing: 1.2, fontSize: 12)),
              const SizedBox(height: 6),
              for (final (keys, action) in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: MergeSemantics(
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SizedBox(
                        width: 170,
                        child: Text(keys, style: const TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.w600)),
                      ),
                      Expanded(child: Text(action, style: const TextStyle(color: AppTheme.subtle))),
                    ]),
                  ),
                ),
            ],
          ]),
        ),
      );
}

class _IconBtn extends StatefulWidget {
  const _IconBtn({required this.tooltip, required this.icon, required this.onTap, this.size = 26, this.color, this.autofocus = false});
  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;
  final double size;
  final Color? color;
  final bool autofocus;
  @override
  State<_IconBtn> createState() => _IconBtnState();
}

class _IconBtnState extends State<_IconBtn> {
  bool pressed = false, focus = false;
  @override
  Widget build(BuildContext context) => Tooltip(
        message: widget.tooltip,
        child: AnimatedScale(
          scale: pressed ? 0.85 : (focus ? 1.15 : 1),
          duration: AppTheme.fast,
          curve: Curves.easeOutBack,
          child: Material(
            color: focus ? const Color(0x33FFFFFF) : Colors.transparent,
            shape: const CircleBorder(),
            child: InkWell(
              autofocus: widget.autofocus,
              customBorder: const CircleBorder(),
              onFocusChange: (v) => setState(() => focus = v),
              onTapDown: (_) => setState(() => pressed = true),
              onTapUp: (_) => setState(() => pressed = false),
              onTapCancel: () => setState(() => pressed = false),
              onTap: widget.onTap,
              child: Padding(padding: const EdgeInsets.all(9), child: Icon(widget.icon, size: widget.size, color: widget.color)),
            ),
          ),
        ),
      );
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.icon, required this.size, required this.onTap});
  final IconData icon;
  final double size;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(
        color: const Color(0x40000000),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: AnimatedSwitcher(
              duration: AppTheme.fast,
              transitionBuilder: (child, a) => ScaleTransition(scale: a, child: child),
              child: Icon(icon, key: ValueKey(icon), size: size),
            ),
          ),
        ),
      );
}

class _Volume extends StatelessWidget {
  const _Volume({required this.c});
  final PlayerController c;
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        _IconBtn(
          tooltip: 'Mute (M)',
          icon: c.isMuted || c.volume == 0 ? Icons.volume_off_rounded : (c.volume < 0.5 ? Icons.volume_down_rounded : Icons.volume_up_rounded),
          onTap: c.toggleMute,
        ),
        SizedBox(width: 96, child: Slider(value: c.isMuted ? 0 : c.volume, onChanged: c.setVolume)),
      ]);
}

class _SpeedButton extends StatelessWidget {
  const _SpeedButton({required this.c, required this.state});
  final PlayerController c;
  final _PlayerScreenState state;
  @override
  Widget build(BuildContext context) {
    String label(double s) => '${s == s.roundToDouble() ? s.toInt() : s}×';
    return PopupMenuButton<double>(
      tooltip: 'Speed ([ and ])',
      initialValue: c.speed,
      onOpened: () {
        state._menuOpen = true;
        state._show();
      },
      onCanceled: () => state._menuOpen = false,
      onSelected: (s) {
        state._menuOpen = false;
        c.setSpeed(s);
      },
      itemBuilder: (_) => [for (final s in PlayerController.speeds) CheckedPopupMenuItem(value: s, checked: s == c.speed, child: Text(label(s)))],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        child: Text(label(c.speed), style: TextStyle(fontWeight: FontWeight.w700, color: c.speed == 1 ? null : AppTheme.accent)),
      ),
    );
  }
}

/// The timeline, with the server's preview pictures above it while dragging or hovering.
class _Scrubber extends StatefulWidget {
  const _Scrubber({required this.c, required this.onActive});
  final PlayerController c;
  final VoidCallback onActive;
  @override
  State<_Scrubber> createState() => _ScrubberState();
}

class _ScrubberState extends State<_Scrubber> {
  double? dragValue;
  double? hoverFraction;

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final total = c.duration > 0 ? c.duration : 1.0;
    final value = (dragValue ?? c.currentTime).clamp(0.0, total);
    final markers = c.item?.markers ?? const <PlexMarker>[];
    return LayoutBuilder(builder: (context, box) {
      final previewAt = dragValue != null ? dragValue! / total : hoverFraction;
      return MouseRegion(
        onHover: (e) => setState(() => hoverFraction = (e.localPosition.dx / box.maxWidth).clamp(0, 1)),
        onExit: (_) => setState(() => hoverFraction = null),
        child: Stack(clipBehavior: Clip.none, children: [
          // Where the intro and credits are.
          for (final m in markers)
            Positioned(
              left: 14 + (box.maxWidth - 28) * (m.start / total).clamp(0, 1),
              width: ((box.maxWidth - 28) * ((m.end - m.start) / total)).clamp(2, box.maxWidth),
              top: 21,
              height: 6,
              child: IgnorePointer(child: DecoratedBox(decoration: BoxDecoration(color: AppTheme.glow.withValues(alpha: 0.35), borderRadius: BorderRadius.circular(3)))),
            ),
          Slider(
            value: value,
            max: total,
            onChangeStart: (v) {
              c.isScrubbing = true;
              setState(() => dragValue = v);
            },
            onChanged: (v) {
              widget.onActive();
              setState(() => dragValue = v);
            },
            onChangeEnd: (v) {
              c.isScrubbing = false;
              c.seek(v);
              setState(() => dragValue = null);
            },
          ),
          if (previewAt != null) _Preview(c: c, fraction: previewAt, width: box.maxWidth),
        ]),
      );
    });
  }
}

class _Preview extends StatelessWidget {
  const _Preview({required this.c, required this.fraction, required this.width});
  final PlayerController c;
  final double fraction, width;
  @override
  Widget build(BuildContext context) {
    final seconds = fraction * c.duration;
    final previews = c.previews;
    const w = 200.0;
    final left = (14 + (width - 28) * fraction - w / 2).clamp(0.0, width - w);
    return Positioned(
      left: left,
      bottom: 44,
      width: w,
      child: IgnorePointer(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (previews != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Container(
                decoration: BoxDecoration(border: Border.all(color: Colors.white24)),
                child: AspectRatio(aspectRatio: 16 / 9, child: Image.memory(previews.frameAt(seconds), fit: BoxFit.cover, gaplessPlayback: true)),
              ),
            ),
          const SizedBox(height: 4),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(color: const Color(0xCC000000), borderRadius: BorderRadius.circular(6)),
            child: Text(formatTime(seconds), style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
          ),
        ]),
      ),
    );
  }
}

// MARK: - Overlays

class _SkipMarker extends StatelessWidget {
  const _SkipMarker({required this.c, required this.raised});
  final PlayerController c;
  final bool raised;
  @override
  Widget build(BuildContext context) {
    final label = c.skipMarkerLabel;
    return AnimatedPositioned(
      duration: AppTheme.medium,
      curve: AppTheme.spring,
      right: 28,
      bottom: raised ? 130 : 40,
      child: AnimatedSwitcher(
        duration: AppTheme.medium,
        transitionBuilder: (child, a) => FadeTransition(opacity: a, child: SlideTransition(position: Tween(begin: const Offset(0.2, 0), end: Offset.zero).animate(a), child: child)),
        child: label == null
            ? const SizedBox.shrink()
            : FilledButton.icon(
                key: ValueKey(label),
                autofocus: DevicePlatform.isTV,
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                ),
                onPressed: c.skipMarker,
                icon: const Icon(Icons.skip_next_rounded),
                label: Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
      ),
    );
  }
}

class _UpNext extends StatelessWidget {
  const _UpNext({required this.c});
  final PlayerController c;
  @override
  Widget build(BuildContext context) {
    final next = c.nextItem!;
    final s = context.read<AppModel>().serverFor(next) ?? context.read<AppModel>().server;
    return Positioned(
      right: 28,
      bottom: 130,
      child: _Card(
        width: 340,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Up next in ${c.upNextSecondsLeft}', style: const TextStyle(color: AppTheme.accent, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Row(children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(width: 120, height: 68, child: Image.network(s?.imageURL(next.landscapePath, 240, 136) ?? '', fit: BoxFit.cover, errorBuilder: (_, _, _) => const ColoredBox(color: AppTheme.card))),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(next.cardTitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                Text(next.cardSubtitle, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppTheme.subtle, fontSize: 12)),
              ]),
            ),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            FilledButton(autofocus: true, onPressed: c.playNext, child: const Text('Play Now')),
            const SizedBox(width: 8),
            TextButton(onPressed: c.cancelUpNext, child: const Text('Cancel')),
          ]),
        ]),
      ),
    );
  }
}

class _StillWatching extends StatelessWidget {
  const _StillWatching({required this.c, required this.compact});
  final PlayerController c;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final left = c.stillWatchingLeft ?? 0;
    if (compact) {
      return Positioned(
        left: 8,
        bottom: 10,
        child: FilledButton(onPressed: c.noteActivity, child: Text('Still here? $left')),
      );
    }
    return Center(
      child: _Card(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.bedtime_rounded, size: 38, color: AppTheme.accent),
          const SizedBox(height: 10),
          const Text('Still watching?', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text('Pausing in $left second${left == 1 ? '' : 's'} so you don\'t miss anything.',
              textAlign: TextAlign.center, style: const TextStyle(color: AppTheme.subtle)),
          const SizedBox(height: 16),
          FilledButton.icon(
            autofocus: true,
            onPressed: c.noteActivity,
            icon: const Icon(Icons.wb_sunny_outlined),
            label: const Text('I\'m Still Here'),
          ),
        ]),
      ),
    );
  }
}

/// The last minutes of the sleep timer, while the sound fades: a quick way to keep going.
class _FadingBanner extends StatelessWidget {
  const _FadingBanner({required this.c, required this.compact});
  final PlayerController c;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: EdgeInsets.only(top: compact ? 8 : 64),
        child: Material(
          color: Colors.black.withValues(alpha: 0.6),
          shape: const StadiumBorder(),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 16, vertical: compact ? 4 : 8),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.nights_stay_rounded, color: AppTheme.accent, size: 18),
              const SizedBox(width: 10),
              Text('Pausing in ${formatTime(c.sleepTimer.remaining.ceilToDouble())}',
                  style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
              const SizedBox(width: 12),
              FilledButton.tonal(onPressed: c.snooze, child: const Text('+${SleepTimer.snoozeMinutes} min')),
              if (!compact) ...[
                const SizedBox(width: 6),
                TextButton(onPressed: c.sleepTimer.cancel, child: const Text('Cancel')),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}

/// Subtitles as set in Settings: size, and a shadow, a dark box or neither behind the text.
TextStyle subtitleStyle({required bool mini}) {
  final prefs = Prefs.instance;
  final scale = prefs.getInt(Prefs.subtitleSize) / 100;
  final base = mini ? 16.0 : (DevicePlatform.isTV ? 40.0 : 34.0);
  final background = prefs.getString(Prefs.subtitleBackground);
  return TextStyle(
    fontSize: base * (scale <= 0 ? 1 : scale),
    color: Colors.white,
    fontWeight: FontWeight.w600,
    backgroundColor: background == 'box' ? Colors.black.withValues(alpha: 0.65) : null,
    shadows: background == 'shadow'
        ? const [Shadow(blurRadius: 6, color: Colors.black), Shadow(blurRadius: 2, color: Colors.black)]
        : null,
  );
}

/// After the sleep timer paused playback.
class _SleptCard extends StatelessWidget {
  const _SleptCard({required this.c});
  final PlayerController c;
  @override
  Widget build(BuildContext context) {
    final doze = c.lastDoze;
    return Center(
      child: _Card(
        width: 400,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.nights_stay_rounded, size: 38, color: AppTheme.accent),
          const SizedBox(height: 10),
          const Text('Sleep well', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text(
            doze == null
                ? 'The sleep timer paused playback and saved your place.'
                : 'You seemed to doze off at ${formatTime(doze.position)}${doze.item.code == null ? '' : ' in ${doze.item.code}'}. Pillowcast remembers where.',
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppTheme.subtle),
          ),
          const SizedBox(height: 16),
          Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
            FilledButton.icon(autofocus: true, onPressed: c.play, icon: const Icon(Icons.play_arrow_rounded), label: const Text('Keep Watching')),
            OutlinedButton.icon(
                onPressed: c.snooze, icon: const Icon(Icons.snooze_rounded), label: const Text('+${SleepTimer.snoozeMinutes} min')),
            if (doze != null)
              OutlinedButton.icon(onPressed: c.returnToDoze, icon: const Icon(Icons.history_rounded), label: const Text('Back to Where I Dozed Off')),
          ]),
        ]),
      ),
    );
  }
}

class _Toast extends StatelessWidget {
  const _Toast({required this.text, required this.compact});
  final String text;
  final bool compact;
  @override
  Widget build(BuildContext context) => Positioned(
        top: compact ? 6 : 80,
        left: 0,
        right: 0,
        child: IgnorePointer(
          child: Center(
            child: TweenAnimationBuilder<double>(
              key: ValueKey(text),
              tween: Tween(begin: 0, end: 1),
              duration: AppTheme.medium,
              curve: Curves.easeOutBack,
              builder: (_, t, child) => Opacity(opacity: t.clamp(0, 1), child: Transform.scale(scale: 0.9 + 0.1 * t, child: child)),
              child: Container(
                constraints: const BoxConstraints(maxWidth: 520),
                padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 18, vertical: compact ? 6 : 10),
                decoration: BoxDecoration(color: const Color(0xE617152A), borderRadius: BorderRadius.circular(22)),
                child: Text(text, textAlign: TextAlign.center, style: TextStyle(fontSize: compact ? 12 : 15)),
              ),
            ),
          ),
        ),
      );
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.message, this.onRetry});
  final String message;
  final VoidCallback? onRetry;
  @override
  Widget build(BuildContext context) => Center(
        child: _Card(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.error_outline_rounded, size: 38, color: AppTheme.offline),
            const SizedBox(height: 10),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            Row(mainAxisSize: MainAxisSize.min, spacing: 12, children: [
              if (onRetry != null) FilledButton(autofocus: true, onPressed: onRetry, child: const Text('Try Again')),
              TextButton(autofocus: onRetry == null, onPressed: () => Navigator.of(context).maybePop(), child: const Text('Close')),
            ]),
          ]),
        ),
      );
}

class _Card extends StatelessWidget {
  const _Card({required this.child, this.width});
  final Widget child;
  final double? width;
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: AppTheme.medium,
        curve: AppTheme.spring,
        builder: (_, t, child) => Opacity(opacity: t, child: Transform.translate(offset: Offset(0, 12 * (1 - t)), child: child)),
        child: Container(
          width: width,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: const Color(0xF017152A),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0x1FFFFFFF)),
            boxShadow: const [BoxShadow(color: Color(0x80000000), blurRadius: 30)],
          ),
          child: child,
        ),
      );
}

// MARK: - Sheets

class _SleepSheet extends StatelessWidget {
  const _SleepSheet({required this.c});
  final PlayerController c;
  @override
  Widget build(BuildContext context) {
    final t = c.sleepTimer;
    void done(void Function() f, String message) {
      f();
      c.flash(message);
      Navigator.pop(context);
    }

    return ListenableBuilder(
      listenable: t,
      builder: (context, _) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.nights_stay_rounded, color: AppTheme.accent),
              const SizedBox(width: 10),
              Text(
                switch (t.mode) {
                  SleepMode.off => 'Sleep timer',
                  SleepMode.countdown => 'Sleeping in ${t.shortLabel}',
                  SleepMode.endOfItem => t.endOfItemLabel,
                },
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
              ),
            ]),
            const SizedBox(height: 4),
            Text(
              'Counts down only while the video plays.${t.fadeOut ? ' The sound fades out over the last ${minutesText((SleepTimer.fadeDuration / 60).round())}.' : ''}',
              style: const TextStyle(color: AppTheme.subtle),
            ),
            if (t.isActive) ...[
              const SizedBox(height: 14),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (t.mode == SleepMode.countdown)
                  FilledButton.tonalIcon(
                      autofocus: true,
                      onPressed: () => done(() => t.extend(SleepTimer.snoozeMinutes), 'Added ${SleepTimer.snoozeMinutes} minutes'),
                      icon: const Icon(Icons.add),
                      label: const Text('${SleepTimer.snoozeMinutes} Minutes')),
                OutlinedButton.icon(onPressed: () => done(t.cancel, 'Sleep timer off'), icon: const Icon(Icons.close), label: const Text('Turn Off')),
              ]),
            ],
            const SizedBox(height: 18),
            const Text('SLEEP IN', style: TextStyle(color: AppTheme.faint, fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 1.2)),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final (i, m) in SleepTimer.presets.indexed)
                ChoiceChip(
                  autofocus: !t.isActive && i == 0,
                  label: Text(minutesText(m)),
                  selected: t.mode == SleepMode.countdown && t.chosenMinutes == m,
                  onSelected: (_) => done(() => t.start(m), 'Sleep timer set for ${minutesText(m)}'),
                ),
            ]),
            const SizedBox(height: 16),
            const Text('OR STOP', style: TextStyle(color: AppTheme.faint, fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 1.2)),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              ChoiceChip(
                label: const Text('When this video ends'),
                selected: t.mode == SleepMode.endOfItem && t.itemsLeft == 0,
                onSelected: (_) => done(() => t.startEndOfItem(0), 'Stopping when this video ends'),
              ),
              if (c.item?.type == 'episode' || c.isSleepMix)
                for (final n in [1, 2, 3])
                  ChoiceChip(
                    label: Text('After $n more episode${n == 1 ? '' : 's'}'),
                    selected: t.mode == SleepMode.endOfItem && t.itemsLeft == n,
                    onSelected: (_) => done(() => t.startEndOfItem(n), 'Stopping after $n more episode${n == 1 ? '' : 's'}'),
                  ),
            ]),
            const SizedBox(height: 16),
            Text('When it ends: ${SleepEndAction.current.title.toLowerCase()}. Change this in Settings.',
                style: const TextStyle(color: AppTheme.faint, fontSize: 12)),
          ]),
        ),
      ),
    );
  }
}

class _TrackSheet extends StatelessWidget {
  const _TrackSheet({required this.c});
  final PlayerController c;
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final hasPlex = c.audioStreams.isNotEmpty || c.subtitleStreams.isNotEmpty;
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const _SheetHeading('Audio'),
              if (hasPlex)
                RadioGroup<int>(
                  groupValue: c.selectedAudioID,
                  onChanged: (v) {
                    if (v != null) c.selectAudio(v);
                  },
                  child: Column(children: [
                    for (final (i, a) in c.audioStreams.indexed) RadioListTile<int>(autofocus: i == 0, value: a.id, title: Text(a.label)),
                  ]),
                )
              else
                for (final a in c.playerAudioTracks)
                  ListTile(title: Text(a.title ?? a.language ?? 'Track ${a.id}'), onTap: () => c.player.setAudioTrack(a)),
              const _SheetHeading('Subtitles'),
              if (hasPlex)
                RadioGroup<int>(
                  groupValue: c.selectedSubtitleID ?? -1,
                  onChanged: (v) => c.selectSubtitle(v == null || v < 0 ? null : v),
                  child: Column(children: [
                    const RadioListTile<int>(value: -1, title: Text('Off')),
                    for (final s in c.subtitleStreams)
                      RadioListTile<int>(value: s.id, title: Text(s.label), subtitle: s.forced ? const Text('Forced') : null),
                  ]),
                )
              else ...[
                ListTile(title: const Text('Off'), onTap: () => c.player.setSubtitleTrack(SubtitleTrack.no())),
                for (final s in c.playerSubtitleTracks)
                  ListTile(title: Text(s.title ?? s.language ?? 'Track ${s.id}'), onTap: () => c.player.setSubtitleTrack(s)),
              ],
            ]),
          ),
        );
      },
    );
  }
}

class _MoreSheet extends StatelessWidget {
  const _MoreSheet({required this.c, required this.aspect});
  final PlayerController c;
  final (int, int) aspect;
  @override
  Widget build(BuildContext context) {
    final w = c.windows;
    return ListenableBuilder(
      listenable: Listenable.merge([c, w]),
      builder: (context, _) => SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            SwitchListTile(
              autofocus: true,
              secondary: const Icon(Icons.visibility_off_outlined),
              title: const Text('Private viewing'),
              subtitle: const Text('Don\'t change watch history or Continue Watching'),
              value: c.isPrivate,
              onChanged: c.isSleepMix ? null : (_) => c.togglePrivate(),
            ),
            if (c.isSleepMix && c.item?.type == 'episode')
              ListTile(
                leading: const Icon(Icons.block_rounded),
                title: const Text('Never play this episode in the mix'),
                subtitle: const Text('Skips to another one'),
                onTap: () {
                  Navigator.of(context).pop();
                  c.neverPlayInMix();
                },
              ),
            SwitchListTile(
              secondary: const Icon(Icons.playlist_play_rounded),
              title: const Text('Play the next episode automatically'),
              value: c.autoplayNext,
              onChanged: c.setAutoplay,
            ),
            SwitchListTile(
              secondary: const Icon(Icons.brightness_2_outlined),
              title: const Text('Dim screen'),
              subtitle: const Text('The picture goes dark while the sound plays on (D)'),
              value: c.isScreenDimmed,
              onChanged: (_) => c.toggleScreenDimmed(),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.wb_twilight_rounded),
              title: const Text('Bedtime look'),
              subtitle: const Text('Dim and warm the picture as the sleep timer ends'),
              value: Prefs.instance.getBool(Prefs.bedtimeLook),
              onChanged: (v) => Prefs.instance.setBool(Prefs.bedtimeLook, v),
            ),
            if (w.canKeepOnTop)
              SwitchListTile(
                secondary: const Icon(Icons.vertical_align_top_rounded),
                title: const Text('Keep on top'),
                subtitle: const Text('Ctrl+Shift+T'),
                value: w.keepOnTop,
                onChanged: (_) => w.toggleKeepOnTop(),
              ),
            if (w.hasMiniPlayer)
              ListTile(
                leading: const Icon(Icons.opacity_rounded),
                title: const Text('Mini player see-through'),
                trailing: DropdownButton<double>(
                  value: w.miniOpacity,
                  underline: const SizedBox.shrink(),
                  items: [
                    for (final o in [1.0, 0.85, 0.7, 0.55, 0.4])
                      DropdownMenuItem(value: o, child: Text(o == 1 ? 'Solid' : '${((1 - o) * 100).round()}%')),
                  ],
                  onChanged: (o) => w.setMiniOpacity(o ?? 1),
                ),
              ),
            if (c.lastDoze != null)
              ListTile(
                leading: const Icon(Icons.history_rounded),
                title: const Text('Back to where I dozed off'),
                onTap: () {
                  Navigator.pop(context);
                  c.returnToDoze();
                },
              ),
          ]),
        ),
      ),
    );
  }
}

class _SheetHeading extends StatelessWidget {
  const _SheetHeading(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Text(text.toUpperCase(), style: const TextStyle(color: AppTheme.accent, fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 1.2)),
      );
}
