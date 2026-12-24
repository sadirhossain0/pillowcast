import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:uuid/uuid.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../core/bedtime.dart';
import '../core/bif.dart';
import '../core/links.dart';
import '../core/platform.dart';
import '../core/plex_api.dart';
import '../core/plex_models.dart';
import '../core/prefs.dart';
import '../core/recovery.dart';
import '../core/sleep_timer.dart';
import '../state/app_model.dart';
import 'activity.dart';
import 'window_modes.dart';

/// The player that's open, for links and keyboard shortcuts.
class PlayerRegistry {
  static PlayerController? current;
  static SleepCommand? _pendingSleep;
  static DateTime? _pendingAt;

  /// A sleep timer from a link that arrived before anything was playing; the next player takes it.
  static void setPendingSleep(SleepCommand c) {
    _pendingSleep = c;
    _pendingAt = DateTime.now();
  }

  static SleepCommand? takePendingSleep() {
    final c = _pendingSleep, at = _pendingAt;
    _pendingSleep = null;
    if (c == null || at == null || DateTime.now().difference(at) > const Duration(minutes: 2)) return null;
    return c;
  }
}

enum AutoSkip { none, skip, toMarkerEnd }

/// What to do on reaching an intro or credits by itself. Skipping credits can start the next episode,
/// but only when it would have started anyway (autoplay, the Sleep Mix, or "after N episodes");
/// otherwise it skips to the end of the credits and stops there.
AutoSkip autoSkipAction(PlexMarker marker,
    {required bool skipIntros, required bool skipCredits, required bool skipGoesToNext, required bool nextWouldPlay}) {
  if (marker.isIntro) return skipIntros ? AutoSkip.skip : AutoSkip.none;
  if (!marker.isCredits || !skipCredits) return AutoSkip.none;
  return skipGoesToNext && !nextWouldPlay ? AutoSkip.toMarkerEnd : AutoSkip.skip;
}

/// Notices when a stream that should be playing has stopped arriving.
class StallWatch {
  static const limit = Duration(seconds: 20);
  DateTime? _since;

  void reset() => _since = null;

  /// True once [stalled] has held for [limit]; then it starts counting again.
  bool update({required bool stalled, required DateTime now}) {
    if (!stalled) {
      _since = null;
      return false;
    }
    if (now.difference(_since ??= now) < limit) return false;
    _since = null;
    return true;
  }
}

/// Plays one video at a time from Plex, with the sleep timer and everything around falling asleep.
class PlayerController extends ChangeNotifier {
  PlayerController(this.app, {Player? player}) : player = player ??
            Player(
              configuration: const PlayerConfiguration(
                title: 'Pillowcast',
                // Debug builds keep mpv's messages, for working out why a video won't play.
                logLevel: kDebugMode ? MPVLogLevel.info : MPVLogLevel.error,
              ),
            ) {
    _setUp();
  }

  final AppModel app;
  final Player player;
  final sleepTimer = SleepTimer();
  final windows = WindowModes();

  static const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];

  PlexItem? item;
  String title = '';
  String subtitle = '';
  bool isPlaying = false;
  bool isBuffering = true;
  double currentTime = 0;
  double duration = 0;
  String? errorMessage;
  bool isTranscoding = false;

  List<PlexStream> audioStreams = [];
  List<PlexStream> subtitleStreams = [];
  int? selectedAudioID;
  int? selectedSubtitleID;

  PlexItem? nextItem;
  int? upNextSecondsLeft;
  bool pausedBySleepTimer = false;
  PlexMarker? activeMarker;
  double speed = 1;
  PreviewThumbnails? previews;
  /// Nothing is reported to the server: watch history and Continue Watching stay as they were.
  bool isPrivate = false;
  bool isSleepMix = false;
  /// The shows a mix picks from: one show when shuffling it, else null for the Sleep Mix list.
  List<MixShow>? _mixShows;
  String get mixLabel => _mixShows == null ? 'Sleep Mix' : 'Shuffle';
  /// The screen goes dark while the sound plays on.
  bool isScreenDimmed = false;
  /// Seconds left before "Still watching?" pauses; null when not asking.
  int? stillWatchingLeft;
  /// Where you were last awake, when the timer stopped playback with nobody around.
  DozeRecord? lastDoze;
  /// A short message over the video.
  String? toast;
  /// 0…1: how dim and warm the bedtime look makes the picture.
  double bedtimeLevel = 0;
  double volume = Prefs.instance.getDouble(Prefs.volume).clamp(0, 100) / 100;
  bool isMuted = false;
  bool autoplayNext = Prefs.instance.getBool(Prefs.autoplay);

  bool isScrubbing = false;
  /// mpv's recent messages, in debug builds.
  final recentLog = <String>[];
  bool _disposed = false;

  PlexServer? _server;
  String _session = const Uuid().v4();
  bool _forceTranscode = false;
  /// From choosing a video until mpv has it open. Until then mpv still reports the previous video's
  /// position, and refuses to seek; a seek made meanwhile waits in [_seekWhenLoaded].
  bool _isLoading = false;
  bool _opened = false;
  double _loadingFrom = 0;
  double? _seekWhenLoaded;
  /// Where the last seek is going, until mpv gets there: it still reports the old position meanwhile.
  double? _seekingTo;
  DateTime _soughtAt = DateTime.now();
  /// Plex drops a stream nobody has read for a few minutes, and mpv then waits on it forever.
  @visibleForTesting
  static Duration reconnectAfterPause = const Duration(minutes: 2);
  /// When this stream was paused; null while it plays, and until it first has.
  DateTime? _pausedAt;
  bool _streamLost = false;
  final _stall = StallWatch();
  /// You (or the sleep timer) paused it, rather than the stream stopping.
  bool _pauseRequested = false;
  /// This stream has played, so if it fails, it's the connection and not the file.
  bool _hasPlayed = false;
  final _recovery = Recovery();
  Timer? _recoveryTimer;
  int _recoveryToken = 0;
  double? _earlyEnd;
  late final SleepWatch _sleepWatch;
  DateTime _lastReport = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _ticker, _upNext, _toastTimer;
  final _subs = <StreamSubscription>[];
  final _autoSkipped = <int>{};
  String? _playlistKey;
  double _timerFade = 1, _idleFade = 1, _fadeLevel = 1;
  DateTime? _stillWatchingDeadline;
  PlexItem? _awakeItem;
  double _awakePosition = 0;
  final _startedWhileIdle = <PlexItem>[];
  /// No position reports for this item until you press play: it played on while you slept.
  String? _quietKey;
  final _mixEpisodes = <String, List<PlexItem>>{};
  final _mixRecent = <String>[];
  bool _tracksApplied = false;
  int _loadToken = 0;

  double get idleSeconds => Activity.idleSeconds;
  bool get hasVideo => item != null || title.isNotEmpty;

  /// Where mpv plays the sound, for tests on machines without a sound card.
  @visibleForTesting
  static String? soundOutput;

  void _setUp() {
    PlayerRegistry.current = this;
    final output = soundOutput, mpv = player.platform;
    if (output != null && mpv is NativePlayer) mpv.setProperty('ao', output);
    _applyVolume();
    _subs.add(player.stream.playing.listen(_playingChanged));
    _subs.add(player.stream.buffering.listen((b) {
      if (b != isBuffering) {
        isBuffering = b;
        _notify();
      }
    }));
    _subs.add(player.stream.duration.listen((d) {
      final s = d.inMilliseconds / 1000;
      if (s > 0 && (duration <= 0 || (s - duration).abs() > 2)) {
        duration = s;
        _notify();
      }
    }));
    _subs.add(player.stream.completed.listen((done) {
      if (done && !_isLoading) _streamEnded();
    }));
    _subs.add(player.stream.error.listen(_playerError));
    if (kDebugMode) {
      _subs.add(player.stream.log.listen((l) {
        recentLog.add('[${l.level}] ${l.prefix}: ${l.text.trim()}');
        if (recentLog.length > 60) recentLog.removeAt(0);
      }));
    }
    _subs.add(player.stream.tracks.listen((_) => _applyTrackChoice()));
    _subs.add(player.stream.width.listen((_) => _notify()));
    _ticker = Timer.periodic(const Duration(milliseconds: 500), (_) => _tick());
    _sleepWatch = SleepWatch(wokeFromSleep);

    sleepTimer.isCounting = () => isPlaying;
    sleepTimer.onTick = _sleepTick;
    sleepTimer.onFire = _sleepTimerFired;
    sleepTimer.onStart = _sleepTimerStarted;
    sleepTimer.addListener(_notify);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // MARK: Loading

  Future<void> load(PlayRequest request) async {
    _bedtimeStart = DateTime.now();
    isPrivate = request.isPrivate;
    _startRequestedSleepTimer(request);
    if (request.startDimmed) {
      isScreenDimmed = true;
      flash('Screen dimmed. Press D or tap the moon to bring the picture back.');
    }
    if (request.testURL != null) {
      final url = request.testURL!;
      title = Uri.parse(url).pathSegments.lastOrNull ?? 'Test stream';
      subtitle = 'Test stream';
      _notify();
      await _openURL(url, const {}, 0);
      return;
    }
    if (request.sleepMix || request.shuffleShow != null) {
      _mixShows = request.shuffleShow == null ? null : [request.shuffleShow!];
      return _startSleepMix();
    }
    final server = app.serverById(request.serverID);
    if (server == null) return _fail('Pillowcast isn\'t connected to a Plex server.');
    _server = server;
    _playlistKey = request.playlistKey;
    try {
      final full = await server.metadata(request.ratingKey);
      final saved = request.resume ? (full.viewOffset ?? 0) / 1000 : 0.0;
      await _begin(full, request.startAt ?? saved);
    } catch (e) {
      _fail(e.toString());
    }
  }

  Future<void> _begin(PlexItem newItem, double resumeAt, {PlexServer? on}) async {
    _finishSession();
    _stopRecovery();
    _earlyEnd = null;
    _quietKey = null;
    if (on != null) _server = on;
    item = newItem;
    errorMessage = null;
    activeMarker = null;
    previews = null;
    _autoSkipped.clear();
    _forceTranscode = false;
    _tracksApplied = false;
    title = newItem.type == 'episode' ? (newItem.grandparentTitle ?? newItem.title) : newItem.title;
    subtitle = switch (newItem.type) {
      'episode' => [newItem.episodeCode, newItem.title].whereType<String>().join(' — '),
      _ => newItem.year?.toString() ?? '',
    };
    final part = newItem.part;
    audioStreams = part?.audioStreams ?? [];
    subtitleStreams = part?.subtitleStreams ?? [];
    selectedAudioID = audioStreams.where((s) => s.selected).firstOrNull?.id ??
        audioStreams.where((s) => s.isDefault).firstOrNull?.id ??
        audioStreams.firstOrNull?.id;
    selectedSubtitleID = subtitleStreams.where((s) => s.selected).firstOrNull?.id;
    duration = (newItem.duration ?? newItem.media.firstOrNull?.duration ?? 0) / 1000;
    currentTime = resumeAt;
    // Started by hand, you're awake; started by autoplay with nobody around, maybe not.
    if (idleSeconds < 10) {
      _noteAwake();
    } else {
      _startedWhileIdle.add(newItem);
    }
    _notify();
    await _startStream(resumeAt);
    _loadNextItem(newItem);
    _loadPreviews(newItem);
  }

  void _loadPreviews(PlexItem forItem) async {
    final server = _server, part = forItem.part;
    if (server == null || part == null || !part.hasPreviewThumbnails) return;
    try {
      final data = await server.previewThumbnails(part.id);
      final parsed = PreviewThumbnails.parse(data);
      if (parsed != null && item?.ratingKey == forItem.ratingKey) {
        previews = parsed;
        _notify();
      }
    } catch (_) {}
  }

  Future<void> _startStream(double position) async {
    final server = _server, current = item;
    if (server == null || current == null) return;
    _session = const Uuid().v4();
    final quality = StreamQuality.current;
    final part = current.part;
    final direct = part == null ? null : server.directPlayURL(part);
    // mpv plays nearly every file as it is; the transcoder is only for a lower quality, or a retry.
    if (direct != null && quality == StreamQuality.original && !_forceTranscode) {
      isTranscoding = false;
      await _openURL(direct, server.streamHeaders(_session), position);
    } else {
      isTranscoding = true;
      await _openURL(server.transcodeURL(current.ratingKey, _session, quality), server.streamHeaders(_session), position);
    }
  }

  Future<void> _openURL(String url, Map<String, String> headers, double resumeAt) async {
    isBuffering = true;
    _isLoading = true;
    _opened = false;
    _pausedAt = null;
    _streamLost = false;
    _pauseRequested = false;
    _hasPlayed = false;
    _stall.reset();
    _seekingTo = null;
    _loadingFrom = resumeAt > 3 ? resumeAt : 0;
    _seekWhenLoaded = null;
    final token = ++_loadToken;
    _notify();
    // Before it opens: choosing it again while it starts can leave mpv waiting for sound that never comes.
    final audio = isTranscoding ? -1 : audioStreams.indexWhere((s) => s.id == selectedAudioID);
    await player.setAudioTrack(audio < 0 ? AudioTrack.auto() : AudioTrack('${audio + 1}', null, null));
    if (token != _loadToken || _disposed) return;
    await player.open(
      Media(url, httpHeaders: headers.isEmpty ? null : headers, start: resumeAt > 3 ? Duration(milliseconds: (resumeAt * 1000).round()) : null),
      play: true,
    );
    if (token != _loadToken) return;
    // open() has cleared the previous video's position and length by now.
    _opened = true;
    await player.setRate(speed);
  }

  /// True once mpv has the new video open (and, when resuming, has gone to its place).
  bool _finishLoading() {
    if (!_isLoading) return true;
    final s = player.state;
    if (!_opened || !(s.position > Duration.zero || (_loadingFrom == 0 && s.duration > Duration.zero))) return false;
    _isLoading = false;
    final target = _seekWhenLoaded;
    _seekWhenLoaded = null;
    if (target == null) return true;
    seek(target);
    // mpv's position catches up by the next tick.
    return false;
  }

  void _playerError(String message) {
    if (message.isEmpty || _disposed) return;
    final lower = message.toLowerCase();
    // mpv reports some harmless things as errors.
    if (!(lower.contains('failed') || lower.contains('error') || lower.contains('cannot') || lower.contains('unrecognized'))) return;
    // Hardware decoding that doesn't work here: mpv falls back to software decoding by itself.
    if (isHardwareDecodingNoise(lower)) return;
    // Lost while paused: play() opens it again, rather than it starting up by itself.
    if (_pauseRequested) {
      _streamLost = true;
      return;
    }
    if (_recovery.isActive) return _retryOrGiveUp();
    if (_hasPlayed) {
      // The connection, not the file. mpv also reports small things it gets past by itself.
      if (isBuffering || !player.state.playing) _reconnect();
      return;
    }
    if (!isTranscoding && item != null && !_forceTranscode) {
      // A file mpv couldn't open directly: retry once through Plex's transcoder.
      _forceTranscode = true;
      _startStream(currentTime);
      return;
    }
    if (player.state.playing) return;
    _fail('This video couldn\'t be played. ($message)');
  }

  static const _hardwareWords = [
    'hwdec', 'hwaccel', 'avhw', 'hardware', 'cuda', 'nvdec', 'dxva', 'd3d11', 'vaapi', 'vdpau', 'vulkan',
    'videotoolbox', 'mediacodec', 'device context', 'file cache', 'surfaces', 'frame pool',
  ];

  @visibleForTesting
  static bool isHardwareDecodingNoise(String message) {
    final lower = message.toLowerCase();
    return _hardwareWords.any(lower.contains);
  }

  void _fail(String message) {
    isBuffering = false;
    errorMessage = message;
    _notify();
  }

  // MARK: Tracks

  /// Applies the chosen subtitles once mpv has listed the file's tracks.
  Future<void> _applyTrackChoice() async {
    if (_tracksApplied || item == null || isTranscoding) return;
    final tracks = player.state.tracks;
    if (_real(tracks.audio).isEmpty && audioStreams.isNotEmpty) return;
    _tracksApplied = true;
    await _applySubtitle(_real(tracks.subtitle));
  }

  List<T> _real<T>(List<T> list) => list.where((t) {
        final id = (t as dynamic).id as String;
        return id != 'auto' && id != 'no';
      }).toList();

  Future<void> _applySubtitle(List<SubtitleTrack> embedded) async {
    final chosen = subtitleStreams.where((s) => s.id == selectedSubtitleID).firstOrNull;
    if (chosen == null) {
      await player.setSubtitleTrack(SubtitleTrack.no());
      return;
    }
    if (chosen.isExternal && _server != null) {
      await player.setSubtitleTrack(SubtitleTrack.uri(_server!.url(chosen.key!, const [], true).toString(),
          title: chosen.label, language: chosen.languageCode));
      return;
    }
    final internal = subtitleStreams.where((s) => !s.isExternal).toList();
    final i = internal.indexWhere((s) => s.id == chosen.id);
    if (i >= 0 && i < embedded.length) await player.setSubtitleTrack(embedded[i]);
  }

  Future<void> selectAudio(int id) async {
    if (id == selectedAudioID) return;
    selectedAudioID = id;
    _notify();
    final part = item?.part;
    if (_server != null && part != null && !isPrivate) {
      unawaited(_server!.selectStreams(part.id, audioID: id).catchError((_) {}));
    }
    if (isTranscoding) return _restartStream();
    final audio = _real(player.state.tracks.audio);
    final i = audioStreams.indexWhere((s) => s.id == id);
    if (i >= 0 && i < audio.length) await player.setAudioTrack(audio[i]);
  }

  /// null turns subtitles off.
  Future<void> selectSubtitle(int? id) async {
    if (id == selectedSubtitleID) return;
    selectedSubtitleID = id;
    _notify();
    final part = item?.part;
    if (_server != null && part != null && !isPrivate) {
      unawaited(_server!.selectStreams(part.id, subtitleID: id ?? 0).catchError((_) {}));
    }
    if (isTranscoding) return _restartStream();
    await _applySubtitle(_real(player.state.tracks.subtitle));
  }

  /// Tracks mpv found itself, for videos without Plex's track list (the test stream).
  List<AudioTrack> get playerAudioTracks => _real(player.state.tracks.audio);
  List<SubtitleTrack> get playerSubtitleTracks => _real(player.state.tracks.subtitle);

  Future<void> _restartStream() async {
    if (isTranscoding && _server != null) unawaited(_server!.stopTranscode(_session));
    _tracksApplied = false;
    await _startStream(currentTime);
  }

  /// A fresh stream from the server, from the same place.
  void _reconnect() {
    if (item == null || _server == null) return;
    final wait = _recovery.next(DateTime.now());
    if (wait == null) {
      _stopRecovery();
      return _fail('The connection to your Plex server was lost, and it isn\'t answering.');
    }
    errorMessage = null;
    isBuffering = true;
    _pausedAt = null;
    _streamLost = false;
    _stall.reset();
    _notify();
    _recoveryTimer?.cancel();
    final token = ++_recoveryToken;
    _recoveryTimer = Timer(wait, () => _openAgain(token));
  }

  Future<void> _openAgain(int token) async {
    // Its address can have changed, on another network for example.
    final found = await app.freshServer(_server!.machineID);
    if (_disposed || token != _recoveryToken) return;
    if (found == null) return _reconnect();
    _server = found;
    // The server answers but the file doesn't play: let Plex convert it.
    if (_recovery.openedInVain()) _forceTranscode = true;
    _recoveryTimer = Timer(const Duration(seconds: 30), _retryOrGiveUp);
    await _restartStream();
  }

  void _retryOrGiveUp() {
    if (!_disposed && _recovery.isActive) _reconnect();
  }

  void _stopRecovery() {
    _recoveryToken++;
    _recoveryTimer?.cancel();
    _recovery.stop();
  }

  bool get isRecovering => _recovery.isActive;

  /// The error card's button.
  void retry() {
    _stopRecovery();
    _reconnect();
  }

  void _streamEnded() {
    if (_recovery.isActive) return;
    if (_pauseRequested) {
      _streamLost = true;
      return;
    }
    if (item != null && endedEarly(position: currentTime, duration: duration, lastEarlyEnd: _earlyEnd)) {
      _earlyEnd = currentTime;
      return _reconnect();
    }
    _itemEnded();
  }

  /// The computer or phone was asleep: the stream is gone, but not your place. It waits for you to press
  /// play, rather than starting to talk in the dark.
  @visibleForTesting
  void wokeFromSleep() {
    if (_disposed || item == null || errorMessage != null) return;
    // An Android phone plays on with its screen off, and can be slow to look at the clock.
    if (DevicePlatform.isAndroid && !DevicePlatform.isTV && isPlaying && !isBuffering) return;
    if (isPlaying || _recovery.isActive || _isLoading) pause();
    _streamLost = true;
  }

  // MARK: Time & state

  void _playingChanged(bool playing) {
    if (playing == isPlaying) return;
    isPlaying = playing;
    _pausedAt = playing || _isLoading ? null : DateTime.now();
    if (playing) {
      pausedBySleepTimer = false;
      _timerFade = sleepTimer.mode == SleepMode.countdown && sleepTimer.fadeOut
          ? min(1, sleepTimer.remaining / SleepTimer.fadeDuration)
          : 1;
      _updateFade();
    } else {
      _endStillWatching();
    }
    _keepAwake(playing);
    _updateBedtimeLook();
    _report(playing ? 'playing' : 'paused');
    windows.playingChanged(playing, _videoAspect);
    _notify();
  }

  void _keepAwake(bool on) {
    // The future fails where there's no way to keep the screen on (Linux without a session bus).
    (on ? WakelockPlus.enable() : WakelockPlus.disable()).catchError((_) {});
  }

  (int, int) get _videoAspect {
    final w = player.state.width ?? 16, h = player.state.height ?? 9;
    return (w <= 0 ? 16 : w, h <= 0 ? 9 : h);
  }

  double get aspectRatio {
    final (w, h) = _videoAspect;
    return w / h;
  }

  void _tick() {
    if (_disposed || !_finishLoading() || isScrubbing) return;
    // Given up waiting for this one: another try is on its way.
    if (_recovery.isActive && _pauseRequested) return;
    final seconds = player.state.position.inMilliseconds / 1000;
    if (!seconds.isFinite) return;
    final seekingTo = _seekingTo;
    final seeking = seekingTo != null &&
        (seconds - seekingTo).abs() > 2 &&
        DateTime.now().difference(_soughtAt) < const Duration(seconds: 10);
    if (!seeking) _seekingTo = null;
    if (isPlaying && !isBuffering && seconds > _loadingFrom + 0.3) {
      _hasPlayed = true;
      if (_recovery.isActive) {
        _recoveryTimer?.cancel();
        _recovery.recovered(DateTime.now());
      }
    }
    if (!seeking && (seconds - currentTime).abs() > 0.05) {
      currentTime = seconds;
      _notify();
    }
    // Only once the stream has loaded, so a server that is down isn't asked over and over.
    if (_stall.update(stalled: isPlaying && isBuffering && !_recovery.isActive, now: DateTime.now())) {
      _reconnect();
      return;
    }
    if (seeking) return;
    _updateMarker(seconds);
    if (isPlaying && DateTime.now().difference(_lastReport) > const Duration(seconds: 10)) _report('playing');
    if (isPlaying) _watchForSleep();
  }

  // MARK: Skip intro & credits

  void _updateMarker(double seconds) {
    final marker = item?.markers.where((m) => seconds >= m.start && seconds < m.end - 0.5).firstOrNull;
    if (marker?.id != activeMarker?.id) {
      activeMarker = marker;
      _notify();
    }
    if (marker == null || !isPlaying || _autoSkipped.contains(marker.id)) return;
    final action = autoSkipAction(
      marker,
      skipIntros: Prefs.instance.getBool(Prefs.autoSkipIntro),
      skipCredits: Prefs.instance.getBool(Prefs.autoSkipCredits),
      skipGoesToNext: markerSkipsToNextEpisode,
      nextWouldPlay: autoplayNext || isSleepMix || sleepTimer.mode == SleepMode.endOfItem,
    );
    if (action == AutoSkip.none) return;
    _autoSkipped.add(marker.id);
    if (action == AutoSkip.toMarkerEnd) {
      activeMarker = null;
      seek(marker.end);
    } else {
      skipMarker();
    }
  }

  /// True when skipping the credits should go straight to the next episode.
  bool get markerSkipsToNextEpisode {
    final m = activeMarker;
    if (m == null || !m.isCredits || nextItem == null) return false;
    if (sleepTimer.mode == SleepMode.endOfItem && sleepTimer.itemsLeft == 0) return false;
    return m.isFinal || m.end >= duration - 3;
  }

  String? get skipMarkerLabel {
    final m = activeMarker;
    if (m == null) return null;
    if (markerSkipsToNextEpisode) return 'Next Episode';
    return m.isIntro ? 'Skip Intro' : 'Skip Credits';
  }

  void skipMarker() {
    final m = activeMarker;
    if (m == null) return;
    final toNext = markerSkipsToNextEpisode;
    activeMarker = null;
    if (toNext) {
      _itemEnded(playNextNow: true);
    } else {
      seek(m.end);
    }
  }

  void _report(String state) {
    final server = _server, current = item;
    if (isPrivate || server == null || current == null || current.ratingKey == _quietKey) return;
    _lastReport = DateTime.now();
    unawaited(server.reportTimeline(current.ratingKey, state, (currentTime * 1000).round(), (duration * 1000).round(), _session));
  }

  bool _ending = false;

  void _itemEnded({bool playNextNow = false}) {
    if (_ending) return;
    _ending = true;
    Future.delayed(const Duration(milliseconds: 500), () => _ending = false);
    final current = item, server = _server;
    if (current != null && server != null) {
      currentTime = duration;
      _report('stopped');
      if (!isPrivate && current.ratingKey != _quietKey) unawaited(server.setWatched(current.ratingKey, true).catchError((_) {}));
    }
    if (sleepTimer.mode == SleepMode.endOfItem) {
      // "After N more episodes" keeps going even with autoplay off.
      if (sleepTimer.itemEnded() || nextItem == null) {
        sleepTimer.cancel();
        _sleepTimerFired();
        return;
      }
      playNextNow ? playNext() : _startUpNext();
      return;
    }
    if (playNextNow) {
      playNext();
    } else if ((autoplayNext || isSleepMix) && nextItem != null) {
      _startUpNext();
    }
    _notify();
  }

  // MARK: Transport

  void play() {
    if (duration > 0 && currentTime >= duration - 1) seek(0);
    final doze = lastDoze;
    if (pausedBySleepTimer && doze != null && DateTime.now().difference(doze.date) < const Duration(minutes: 5)) {
      final saved = SleepJournal.shared.records.where((r) => r.id == doze.id).firstOrNull;
      if (saved != null && !saved.answered) {
        // Back within five minutes: you weren't asleep after all.
        SleepJournal.shared.remove(doze.id);
        lastDoze = null;
      }
    }
    pausedBySleepTimer = false;
    _quietKey = null;
    noteActivity();
    if (_recovery.isActive) return;
    _pauseRequested = false;
    final pausedAt = _pausedAt;
    if (errorMessage != null && item != null) {
      retry();
    } else if (_streamLost || (pausedAt != null && DateTime.now().difference(pausedAt) > reconnectAfterPause)) {
      _reconnect();
    } else {
      player.play();
    }
    _updateBedtimeLook();
  }

  void pause() {
    _pauseRequested = true;
    if (_recovery.isActive) {
      // Stop trying; pressing play tries again.
      _stopRecovery();
      _streamLost = true;
      isBuffering = false;
      _notify();
    }
    player.pause();
  }

  /// False while the app is in the background with the screen off: decodes sound only, which saves battery.
  bool videoOutput = true;
  Future<void> setVideoOutput(bool on) async {
    if (on == videoOutput) return;
    videoOutput = on;
    await player.setVideoTrack(on ? VideoTrack.auto() : VideoTrack.no());
  }

  void togglePlayPause() => isPlaying || _recovery.isActive ? pause() : play();

  /// One more stretch: adds to a running timer, or after the timer paused playback, plays on with a fresh one.
  void snooze() {
    const minutes = SleepTimer.snoozeMinutes;
    if (sleepTimer.mode == SleepMode.countdown) {
      sleepTimer.extend(minutes);
    } else {
      sleepTimer.start(minutes);
      if (!isPlaying) play();
    }
    flash('Sleep timer: $minutes more minutes');
  }

  void toggleScreenDimmed() {
    isScreenDimmed = !isScreenDimmed;
    flash(isScreenDimmed ? 'Screen dimmed. Press D or tap the moon to bring the picture back.' : 'Picture back on');
    _notify();
  }

  /// When this night's watching began, or the sleep timer was last set: for [SleepStats].
  DateTime _bedtimeStart = DateTime.now();

  void _sleepTimerStarted() {
    _bedtimeStart = DateTime.now();
    if (!Prefs.instance.getBool(Prefs.hideSubtitlesWhenSleeping)) return;
    if (selectedSubtitleID != null) {
      unawaited(selectSubtitle(null));
    } else if (player.state.track.subtitle.id == 'no') {
      return;
    } else {
      unawaited(player.setSubtitleTrack(SubtitleTrack.no()));
    }
    flash('Subtitles off while you fall asleep');
  }

  void skip(double seconds) => seek(currentTime + seconds);

  void seek(double seconds) {
    final upper = duration > 1 ? duration - 1 : max(seconds, 0.0);
    final target = seconds.clamp(0.0, upper).toDouble();
    currentTime = target;
    if (_isLoading) {
      _seekWhenLoaded = target;
      _notify();
      return;
    }
    _seekingTo = target;
    _soughtAt = DateTime.now();
    player.seek(Duration(milliseconds: (target * 1000).round()));
    _report(isPlaying ? 'playing' : 'paused');
    _notify();
  }

  // MARK: Speed & volume

  void setSpeed(double value) {
    speed = value;
    player.setRate(value);
    _notify();
  }

  void changeSpeed(int step) {
    final i = speeds.indexOf(speed);
    setSpeed(speeds[((i < 0 ? speeds.indexOf(1) : i) + step).clamp(0, speeds.length - 1)]);
    flash('Speed ${speed == speed.roundToDouble() ? speed.toInt() : speed}×');
  }

  void setVolume(double v) {
    volume = v.clamp(0, 1);
    isMuted = false;
    Prefs.instance.setDouble(Prefs.volume, volume * 100);
    _applyVolume();
    _notify();
  }

  void changeVolume(double delta) => setVolume(volume + delta);

  void toggleMute() {
    isMuted = !isMuted;
    _applyVolume();
    _notify();
  }

  void _applyVolume() => player.setVolume(isMuted ? 0 : (volume * _fadeLevel * 100).clamp(0, 100));

  void setAutoplay(bool v) {
    autoplayNext = v;
    Prefs.instance.setBool(Prefs.autoplay, v);
    _notify();
  }

  // MARK: Up next

  void _loadNextItem(PlexItem current) async {
    nextItem = null;
    final server = _server;
    if (isSleepMix) {
      final next = await _nextMixEpisode(current.id);
      if (item?.id == current.id) {
        nextItem = next;
        _notify();
      }
      return;
    }
    if (server == null) return;
    try {
      if (_playlistKey != null) {
        final items = await server.playlistItems(_playlistKey!);
        final i = items.indexWhere((x) => x.ratingKey == current.ratingKey);
        if (i >= 0 && item?.ratingKey == current.ratingKey) {
          nextItem = items.skip(i + 1).where((x) => x.isPlayable).firstOrNull;
          _notify();
        }
        return;
      }
      if (current.type != 'episode' || current.grandparentRatingKey == null) return;
      final episodes = await server.allLeaves(current.grandparentRatingKey!);
      final i = episodes.indexWhere((e) => e.ratingKey == current.ratingKey);
      if (i >= 0 && i + 1 < episodes.length && item?.ratingKey == current.ratingKey) {
        nextItem = episodes[i + 1];
        _notify();
      }
    } catch (_) {}
  }

  void _startUpNext() {
    _upNext?.cancel();
    upNextSecondsLeft = 10;
    _notify();
    _upNext = Timer.periodic(const Duration(seconds: 1), (t) {
      final left = (upNextSecondsLeft ?? 1) - 1;
      if (left <= 0) {
        t.cancel();
        playNext();
      } else {
        upNextSecondsLeft = left;
        _notify();
      }
    });
  }

  void cancelUpNext() {
    _upNext?.cancel();
    _upNext = null;
    upNextSecondsLeft = null;
    _notify();
  }

  Future<void> playNext() async {
    cancelUpNext();
    final next = nextItem, current = _server;
    if (next == null || current == null) return;
    final target = _mixServer(next) ?? current;
    isBuffering = true;
    _notify();
    try {
      final full = await target.metadata(next.ratingKey);
      await _begin(full, isSleepMix ? 0 : (full.viewOffset ?? 0) / 1000, on: target);
    } catch (e) {
      _fail(e.toString());
    }
  }

  // MARK: Sleep timer

  void _startRequestedSleepTimer(PlayRequest r) {
    if (r.sleepMinutes != null && r.sleepMinutes! > 0) {
      sleepTimer.start(r.sleepMinutes!);
    } else if (r.sleepAfterEpisodes != null) {
      sleepTimer.startEndOfItem(r.sleepAfterEpisodes!);
    } else {
      PlayerRegistry.takePendingSleep()?.apply(sleepTimer);
    }
  }

  void _sleepTick(double remaining) {
    if (sleepTimer.mode != SleepMode.countdown || !sleepTimer.fadeOut || remaining >= SleepTimer.fadeDuration) {
      _timerFade = 1;
    } else {
      _timerFade = max(0, remaining / SleepTimer.fadeDuration);
    }
    _updateFade();
    _updateBedtimeLook();
  }

  void _updateFade() {
    final level = min(_timerFade, _idleFade);
    if (level != _fadeLevel) {
      _fadeLevel = level;
      _applyVolume();
    }
  }

  void _sleepTimerFired() {
    pause();
    cancelUpNext();
    _endStillWatching();
    pausedBySleepTimer = true;
    _timerFade = 1;
    _updateFade();
    _report('paused');
    if (idleSeconds >= 120) {
      SleepStats.shared.note(start: _bedtimeStart, lastActive: DateTime.now().subtract(Duration(milliseconds: (idleSeconds * 1000).round())));
    }
    _noteDozedOff();
    if (Prefs.instance.getBool(Prefs.bedtimeLook)) _setBedtimeLevel(1);
    _keepAwake(false);
    final action = SleepEndAction.current;
    if (action != SleepEndAction.pause) {
      // Give the server a moment to record the position first.
      Future.delayed(const Duration(seconds: 2), () {
        if (action == SleepEndAction.displayOff) DevicePlatform.turnOffDisplay();
        if (action == SleepEndAction.sleepDevice) DevicePlatform.sleepDevice();
      });
    }
    _notify();
  }

  // MARK: Bedtime: "Still watching?", dozing off, the bedtime look

  /// Input the idle time can't see, or "I'm still here".
  void noteActivity() {
    Activity.note();
    _noteAwake();
    if (_stillWatchingDeadline != null) {
      _endStillWatching();
      _updateBedtimeLook();
    }
  }

  void _noteAwake() {
    final current = item;
    if (current == null) return;
    _awakeItem = current;
    _awakePosition = currentTime;
    _startedWhileIdle.clear();
  }

  void _watchForSleep() {
    final idle = idleSeconds;
    if (idle < 3) _noteAwake();
    final deadline = _stillWatchingDeadline;
    if (deadline != null) {
      if (idle < 1.5) {
        _endStillWatching();
      } else {
        final left = deadline.difference(DateTime.now()).inMilliseconds / 1000;
        final seconds = max(0, left.ceil());
        if (seconds != stillWatchingLeft) {
          stillWatchingLeft = seconds;
          _notify();
        }
        _idleFade = sleepTimer.fadeOut ? (left / StillWatching.grace).clamp(0, 1).toDouble() : 1;
        _updateFade();
        if (left <= 0) {
          _sleepTimerFired();
          return;
        }
      }
    } else {
      final minutes = StillWatching.minutes;
      if (minutes > 0 && isPlaying && idle >= minutes * 60) {
        _stillWatchingDeadline = DateTime.now().add(Duration(seconds: StillWatching.grace.round()));
        stillWatchingLeft = StillWatching.grace.round();
        _notify();
      }
    }
    _updateBedtimeLook();
  }

  /// Test hook: ask "Still watching?" now.
  @visibleForTesting
  void askStillWatchingNow({double grace = StillWatching.grace}) {
    _stillWatchingDeadline = DateTime.now().add(Duration(milliseconds: (grace * 1000).round()));
    stillWatchingLeft = grace.ceil();
    _notify();
  }

  void _endStillWatching() {
    if (_stillWatchingDeadline == null && stillWatchingLeft == null) return;
    _stillWatchingDeadline = null;
    stillWatchingLeft = null;
    _idleFade = 1;
    _updateFade();
    _notify();
  }

  /// After playback stopped with nobody around: remembers where you were last awake, and what played after.
  void _noteDozedOff() {
    final awake = _awakeItem, current = item;
    if (isPrivate || awake == null || idleSeconds < 120) return;
    final slept = _startedWhileIdle.where((i) => i.id != awake.id).toList();
    final record = DozeRecord(
      date: DateTime.now(),
      item: JournalItem.of(awake),
      position: _awakePosition,
      itemFinished: awake.id != current?.id,
      sleptThrough: slept.map(JournalItem.of).toList(),
    );
    SleepJournal.shared.add(record);
    lastDoze = record;
    if (current != null && slept.any((s) => s.id == current.id)) _quietKey = current.ratingKey;
    if (SleptThroughMode.current != SleptThroughMode.keepUnwatched) return;
    if (awake.id == current?.id) seek(_awakePosition);
    Future.delayed(const Duration(seconds: 3), () => SleepJournal.shared.keepUnwatched(record, app.serverById));
  }

  /// "Back to where you dozed off", on the sleep timer's card.
  Future<void> returnToDoze() async {
    final doze = lastDoze;
    if (doze == null) return;
    lastDoze = null;
    if (doze.item.id == item?.id) {
      SleepJournal.shared.remove(doze.id);
      seek(doze.position);
      play();
      return;
    }
    final target = app.serverById(doze.item.serverID) ?? _server;
    if (target == null) return;
    isBuffering = true;
    _notify();
    final saved = SleepJournal.shared.records.where((r) => r.id == doze.id).firstOrNull;
    if (saved?.needsAnswer ?? false) await SleepJournal.shared.keepUnwatched(doze, app.serverById);
    SleepJournal.shared.remove(doze.id);
    try {
      final full = await target.metadata(doze.item.ratingKey);
      await _begin(full, doze.position, on: target);
    } catch (e) {
      _fail(e.toString());
    }
  }

  /// Dims the picture and warms it as the sleep timer runs out.
  void _updateBedtimeLook() {
    if (pausedBySleepTimer) return;
    var level = 0.0;
    if (Prefs.instance.getBool(Prefs.bedtimeLook)) {
      if (sleepTimer.mode == SleepMode.countdown) {
        final ramp = min(600.0, (sleepTimer.chosenMinutes ?? 10) * 60.0);
        level = 1 - sleepTimer.remaining / max(ramp, 1);
      } else if (sleepTimer.mode == SleepMode.endOfItem && sleepTimer.itemsLeft == 0 && duration > 0) {
        level = 1 - (duration - currentTime) / min(600, duration);
      }
      final left = stillWatchingLeft;
      if (left != null) level = max(level, 1 - left / StillWatching.grace);
    }
    _setBedtimeLevel(level);
  }

  void _setBedtimeLevel(double value) {
    final level = value.clamp(0.0, 1.0);
    if ((level - bedtimeLevel).abs() > 0.003 || (level == 0 && bedtimeLevel != 0)) {
      bedtimeLevel = level;
      _notify();
    }
  }

  // MARK: Sleep Mix

  Future<void> _startSleepMix() async {
    isSleepMix = true;
    isPrivate = true;
    if ((_mixShows ?? SleepMix.shared.shows).isEmpty) {
      return _fail('Your Sleep Mix is empty. Pick a few comfort shows under Sleep Mix first.');
    }
    final pick = await _nextMixEpisode(null);
    final target = pick == null ? null : (_mixServer(pick) ?? app.server);
    if (pick == null || target == null) return _fail('Couldn\'t reach the servers your Sleep Mix shows are on.');
    try {
      final full = await target.metadata(pick.ratingKey);
      await _begin(full, 0, on: target);
    } catch (e) {
      _fail(e.toString());
    }
  }

  PlexServer? _mixServer(PlexItem i) => i.serverID.isEmpty ? null : app.serverById(i.serverID);

  /// A random episode of a random Sleep Mix show, avoiding ones played recently.
  Future<PlexItem?> _nextMixEpisode(String? current) async {
    final rng = Random();
    final shows = [...(_mixShows ?? SleepMix.shared.shows)]..shuffle(rng);
    for (final show in shows) {
      final server = app.serverById(show.serverID);
      if (server == null) continue;
      var episodes = _mixEpisodes[show.id];
      if (episodes == null) {
        try {
          episodes = await server.allLeaves(show.ratingKey);
          _mixEpisodes[show.id] = episodes;
        } catch (_) {
          continue;
        }
      }
      if (episodes.isEmpty) continue;
      final mix = SleepMix.shared;
      final pool = SleepMix.pool(episodes, current: current, recent: _mixRecent, blocked: mix.blocked, watchedOnly: mix.watchedOnly);
      if (pool.isEmpty) continue;
      final pick = pool[rng.nextInt(pool.length)];
      _mixRecent.add(pick.id);
      if (_mixRecent.length > 40) _mixRecent.removeRange(0, _mixRecent.length - 40);
      return pick;
    }
    return null;
  }

  /// Keeps this episode out of the Sleep Mix for good, and moves on to another.
  Future<void> neverPlayInMix() async {
    final current = item;
    if (!isSleepMix || current == null) return;
    SleepMix.shared.block(current);
    flash('The Sleep Mix won\'t play this episode again.');
    nextItem ??= await _nextMixEpisode(current.id);
    await playNext();
  }

  // MARK: Private viewing & messages

  void togglePrivate() {
    if (isSleepMix) return;
    isPrivate = !isPrivate;
    if (!isPrivate) _report(isPlaying ? 'playing' : 'paused');
    flash(isPrivate ? 'Private: this won\'t change your watch history' : 'Private viewing is off');
  }

  void flash(String message) {
    toast = message;
    _toastTimer?.cancel();
    _toastTimer = Timer(Duration(seconds: message.length > 50 ? 6 : 3), () {
      toast = null;
      _notify();
    });
    _notify();
  }

  // MARK: Ending

  void _finishSession() {
    if (item != null) _report('stopped');
    if (isTranscoding && _server != null) unawaited(_server!.stopTranscode(_session));
    cancelUpNext();
  }

  Future<void> shutdown() async {
    if (_disposed) return;
    _finishSession();
    _keepAwake(false);
    await windows.leavePlayer();
    if (PlayerRegistry.current == this) PlayerRegistry.current = null;
    app.playbackDidEnd();
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    _upNext?.cancel();
    _toastTimer?.cancel();
    _recoveryTimer?.cancel();
    _sleepWatch.dispose();
    for (final s in _subs) {
      s.cancel();
    }
    sleepTimer.removeListener(_notify);
    sleepTimer.dispose();
    windows.dispose();
    if (PlayerRegistry.current == this) PlayerRegistry.current = null;
    player.dispose();
    super.dispose();
  }
}
