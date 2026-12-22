import 'bedtime.dart';
import 'plex_models.dart';
import 'sleep_timer.dart';

/// What the player is asked to play.
class PlayRequest {
  final String ratingKey;
  final String serverID;
  final bool resume;
  /// Seconds; overrides the saved resume point.
  final double? startAt;
  final String? playlistKey;
  /// A stream to play without Plex (tests and the demo).
  final String? testURL;
  final bool sleepMix;
  /// Random episodes of this one show, one after another (a one-show Sleep Mix).
  final MixShow? shuffleShow;
  final bool isPrivate;
  final int? sleepMinutes;
  final int? sleepAfterEpisodes;
  /// Start with the screen dimmed and the sound playing (Go to Sleep).
  final bool startDimmed;

  const PlayRequest({
    required this.ratingKey,
    this.serverID = '',
    this.resume = true,
    this.startAt,
    this.playlistKey,
    this.testURL,
    this.sleepMix = false,
    this.shuffleShow,
    this.isPrivate = false,
    this.sleepMinutes,
    this.sleepAfterEpisodes,
    this.startDimmed = false,
  });

  factory PlayRequest.mix(int minutes) =>
      PlayRequest(ratingKey: 'sleep-mix', resume: false, sleepMix: true, isPrivate: true, sleepMinutes: minutes > 0 ? minutes : null);

  PlayRequest copyWith({bool? isPrivate, int? sleepMinutes, int? sleepAfterEpisodes, bool? startDimmed}) => PlayRequest(
        ratingKey: ratingKey,
        serverID: serverID,
        resume: resume,
        startAt: startAt,
        playlistKey: playlistKey,
        testURL: testURL,
        sleepMix: sleepMix,
        isPrivate: isPrivate ?? this.isPrivate,
        sleepMinutes: sleepMinutes ?? this.sleepMinutes,
        sleepAfterEpisodes: sleepAfterEpisodes ?? this.sleepAfterEpisodes,
        startDimmed: startDimmed ?? this.startDimmed,
      );
}

/// Go to Sleep: one tap for bedtime. It plays the Sleep Mix, or else what you were last watching,
/// with the sleep timer from Bedtime settings and, if chosen there, the screen dimmed.
class GoToSleep {
  GoToSleep._({this.item, required this.minutes, required this.dims, required this.mixCount});

  static const timerChoices = [0, 15, 30, 45, 60, 90, 120];

  /// The video to play, or null for the Sleep Mix.
  final PlexItem? item;
  final int minutes;
  final bool dims;
  final int mixCount;

  /// Null when there's nothing to start: an empty Sleep Mix and nothing in Continue Watching.
  static GoToSleep? plan({required List<PlexItem> continueWatching, required int mixCount, required int minutes, required bool dims}) {
    if (mixCount > 0) return GoToSleep._(minutes: minutes, dims: dims, mixCount: mixCount);
    final item = continueWatching.where((i) => i.isPlayable).firstOrNull;
    if (item == null) return null;
    return GoToSleep._(item: item, minutes: minutes, dims: dims, mixCount: 0);
  }

  PlayRequest get request {
    final i = item;
    final base = i == null
        ? PlayRequest.mix(minutes)
        : PlayRequest(ratingKey: i.ratingKey, serverID: i.serverID, sleepMinutes: minutes > 0 ? minutes : null);
    return base.copyWith(startDimmed: dims);
  }

  /// "Your Sleep Mix (3 shows) · 60-minute sleep timer · screen dimmed"
  String get summary {
    final i = item;
    final what = i == null
        ? 'Your Sleep Mix ($mixCount ${mixCount == 1 ? 'show' : 'shows'})'
        : i.type == 'episode' && i.grandparentTitle != null
            ? '${i.grandparentTitle} S${i.parentIndex ?? 0} E${i.index ?? 0}'
            : i.title;
    return [what, minutes > 0 ? '$minutes-minute sleep timer' : 'no sleep timer', if (dims) 'screen dimmed'].join(' · ');
  }
}

/// A sleep timer setting, from the menus or from a link.
sealed class SleepCommand {
  const SleepCommand();
  void apply(SleepTimer timer);
  String get confirmation;
}

class SleepMinutes extends SleepCommand {
  const SleepMinutes(this.minutes);
  final int minutes;
  @override
  void apply(SleepTimer timer) => timer.start(minutes);
  @override
  String get confirmation => 'Sleep timer set for ${minutesText(minutes)}';
  @override
  bool operator ==(Object other) => other is SleepMinutes && other.minutes == minutes;
  @override
  int get hashCode => minutes;
}

/// Stop when this video ends, after this many more episodes.
class SleepAfterEpisodes extends SleepCommand {
  const SleepAfterEpisodes(this.more);
  final int more;
  @override
  void apply(SleepTimer timer) => timer.startEndOfItem(more);
  @override
  String get confirmation =>
      more == 0 ? 'Stopping when this video ends' : 'Stopping after $more more episode${more == 1 ? '' : 's'}';
  @override
  bool operator ==(Object other) => other is SleepAfterEpisodes && other.more == more;
  @override
  int get hashCode => 1000 + more;
}

class SleepOff extends SleepCommand {
  const SleepOff();
  @override
  void apply(SleepTimer timer) => timer.cancel();
  @override
  String get confirmation => 'Sleep timer off';
  @override
  bool operator ==(Object other) => other is SleepOff;
  @override
  int get hashCode => -1;
}

/// pillowcast:// links, for shortcuts, home-screen widgets, Tasker, `start pillowcast://…` on Windows:
///
///     pillowcast://play?show=The%20Office          the next episode of a show
///     pillowcast://play?title=Arrival&private=1    a movie, without touching watch history
///     pillowcast://play?show=Friends&sleep=45      …with a 45-minute sleep timer
///     pillowcast://sleep?minutes=45                sleep timer on what's playing
///     pillowcast://sleep?episodes=2                finish this episode, play 2 more, then stop
///     pillowcast://sleep?off                       cancel the sleep timer
///     pillowcast://pause  ·  resume  ·  toggle
///     pillowcast://mix?sleep=60                    start the Sleep Mix
sealed class ShortcutLink {
  const ShortcutLink();

  static ShortcutLink? parse(Uri url) {
    if (url.scheme.toLowerCase() != 'pillowcast') return null;
    final query = <String, String>{for (final e in url.queryParameters.entries) e.key.toLowerCase(): e.value};
    final verb = (url.host.isNotEmpty ? url.host : url.path).replaceAll('/', '').toLowerCase();
    final sleep = sleepCommand(query);
    switch (verb) {
      case 'play':
      case 'watch':
        final isPrivate = const ['', '1', 'true', 'yes'].contains((query['private'] ?? 'no').toLowerCase());
        final show = query['show'];
        if (show != null && show.isNotEmpty) return LinkPlay(show, showsOnly: true, isPrivate: isPrivate, sleep: sleep);
        final title = query['title'] ?? query['q'];
        if (title != null && title.isNotEmpty) return LinkPlay(title, showsOnly: false, isPrivate: isPrivate, sleep: sleep);
        return null;
      case 'sleep':
      case 'timer':
        return sleep == null ? null : LinkSleep(sleep);
      case 'pause':
        return const LinkPause();
      case 'resume':
        return const LinkResume();
      case 'toggle':
      case 'playpause':
      case 'play-pause':
        return const LinkToggle();
      case 'mix':
      case 'sleepmix':
      case 'sleep-mix':
        return LinkMix(int.tryParse(query['sleep'] ?? query['minutes'] ?? ''));
    }
    return null;
  }

  static SleepCommand? sleepCommand(Map<String, String> query) {
    if (query.containsKey('off') || query.containsKey('cancel')) return const SleepOff();
    final text = query['minutes'] ?? query['sleep'];
    final minutes = text == null ? null : int.tryParse(text);
    if (minutes != null) return minutes > 0 ? SleepMinutes(minutes > 1440 ? 1440 : minutes) : const SleepOff();
    final episodes = int.tryParse(query['episodes'] ?? '');
    if (episodes != null) return SleepAfterEpisodes(episodes.clamp(0, 20));
    if (query.containsKey('end')) return const SleepAfterEpisodes(0);
    return null;
  }
}

class LinkPlay extends ShortcutLink {
  const LinkPlay(this.query, {required this.showsOnly, this.isPrivate = false, this.sleep});
  final String query;
  final bool showsOnly, isPrivate;
  final SleepCommand? sleep;
}

class LinkSleep extends ShortcutLink {
  const LinkSleep(this.command);
  final SleepCommand command;
}

class LinkPause extends ShortcutLink {
  const LinkPause();
}

class LinkResume extends ShortcutLink {
  const LinkResume();
}

class LinkToggle extends ShortcutLink {
  const LinkToggle();
}

class LinkMix extends ShortcutLink {
  const LinkMix(this.minutes);
  final int? minutes;
}
