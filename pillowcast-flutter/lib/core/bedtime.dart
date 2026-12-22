import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'plex_api.dart';
import 'plex_models.dart';
import 'prefs.dart';

/// "Still watching?": after this long with no input, ask quietly, then fade out and pause.
class StillWatching {
  static const choices = [0, 30, 45, 60, 90, 120];
  /// How long the question waits for an answer before pausing.
  static const grace = 60.0;
  static int get minutes => Prefs.instance.getInt(Prefs.stillWatching);
  static String title(int minutes) => minutes == 0 ? 'Never' : 'After ${minutesText(minutes)}';
}

/// What happens to episodes that played on while you were probably asleep.
enum SleptThroughMode {
  ask('Ask me afterwards'),
  keepUnwatched('Keep them unwatched'),
  countAsWatched('Count them as watched');

  const SleptThroughMode(this.title);
  final String title;

  static SleptThroughMode get current =>
      values.firstWhere((m) => m.name == Prefs.instance.getString(Prefs.sleptThrough), orElse: () => ask);
}

/// A video as the sleep journal remembers it.
class JournalItem {
  final String serverID, ratingKey, title;
  final String? showKey;
  final int? season, episode;
  /// It had been watched before tonight: a rewatch stays watched.
  final bool wasWatched;

  JournalItem({
    required this.serverID,
    required this.ratingKey,
    required this.title,
    this.showKey,
    this.season,
    this.episode,
    this.wasWatched = false,
  });

  factory JournalItem.of(PlexItem item) {
    final isEpisode = item.type == 'episode';
    return JournalItem(
      serverID: item.serverID,
      ratingKey: item.ratingKey,
      showKey: item.grandparentRatingKey,
      title: isEpisode ? (item.grandparentTitle ?? item.title) : item.title,
      season: isEpisode ? item.parentIndex : null,
      episode: isEpisode ? item.index : null,
      wasWatched: item.isWatched,
    );
  }

  String get id => '$serverID/$ratingKey';
  String? get code => episode == null ? null : (season != null ? 'S$season E$episode' : 'E$episode');

  Map<String, dynamic> toJson() => {
        'serverID': serverID,
        'ratingKey': ratingKey,
        'title': title,
        'showKey': showKey,
        'season': season,
        'episode': episode,
        'wasWatched': wasWatched,
      };

  factory JournalItem.fromJson(Map<String, dynamic> j) => JournalItem(
        serverID: j['serverID'] as String? ?? '',
        ratingKey: j['ratingKey'] as String? ?? '',
        title: j['title'] as String? ?? '',
        showKey: j['showKey'] as String?,
        season: j['season'] as int?,
        episode: j['episode'] as int?,
        wasWatched: j['wasWatched'] as bool? ?? false,
      );
}

/// One night: where you were last awake, and what played after that.
class DozeRecord {
  final String id;
  final DateTime date;
  final JournalItem item;
  /// Seconds into [item] when you last touched the device.
  final double position;
  /// [item] played on to its end after you dozed off.
  final bool itemFinished;
  final List<JournalItem> sleptThrough;
  bool answered, bannerDismissed;

  DozeRecord({
    String? id,
    required this.date,
    required this.item,
    required this.position,
    this.itemFinished = false,
    this.sleptThrough = const [],
    this.answered = false,
    this.bannerDismissed = false,
  }) : id = id ?? '${date.microsecondsSinceEpoch}';

  bool get needsAnswer => sleptThrough.isNotEmpty && !answered && SleptThroughMode.current != SleptThroughMode.countAsWatched;

  /// "episodes 4–6", "episode 4", or "the next 2 videos".
  String get sleptSummary {
    final numbers = sleptThrough.map((e) => e.episode).whereType<int>().toList();
    final oneSeason = sleptThrough.map((e) => '${e.title}|${e.season ?? -1}').toSet().length == 1;
    if (oneSeason && numbers.length == sleptThrough.length && numbers.isNotEmpty) {
      if (numbers.length == 1) return 'episode ${numbers.first}';
      final first = numbers.first, last = numbers.last;
      final consecutive = [for (var i = 0; i < numbers.length; i++) numbers[i] == first + i].every((x) => x);
      if (first < last && consecutive) return 'episodes $first–$last';
      return 'episodes ${numbers.join(', ')}';
    }
    return sleptThrough.length == 1 ? 'the next video' : 'the next ${sleptThrough.length} videos';
  }

  /// "last night", "earlier tonight", "yesterday", "on Tuesday".
  String whenText([DateTime? now]) {
    now ??= DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(date.year, date.month, date.day);
    final hour = date.hour;
    if (day == today) {
      if (hour < 6) return 'last night';
      return hour >= 18 ? 'earlier tonight' : 'earlier today';
    }
    if (day == today.subtract(const Duration(days: 1))) return hour >= 18 ? 'last night' : 'yesterday';
    const names = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
    return 'on ${names[date.weekday - 1]}';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'date': date.toIso8601String(),
        'item': item.toJson(),
        'position': position,
        'itemFinished': itemFinished,
        'sleptThrough': sleptThrough.map((e) => e.toJson()).toList(),
        'answered': answered,
        'bannerDismissed': bannerDismissed,
      };

  factory DozeRecord.fromJson(Map<String, dynamic> j) => DozeRecord(
        id: j['id'] as String?,
        date: DateTime.tryParse(j['date'] as String? ?? '') ?? DateTime.now(),
        item: JournalItem.fromJson((j['item'] as Map).cast()),
        position: (j['position'] as num?)?.toDouble() ?? 0,
        itemFinished: j['itemFinished'] as bool? ?? false,
        sleptThrough: ((j['sleptThrough'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => JournalItem.fromJson(e.cast()))
            .toList(),
        answered: j['answered'] as bool? ?? false,
        bannerDismissed: j['bannerDismissed'] as bool? ?? false,
      );
}

/// How long it takes you to fall asleep: from starting to watch (or setting a sleep timer) to the last
/// time you touched the device, on nights the sleep timer ended with nobody around. Kept on this device only.
class SleepStats extends ChangeNotifier {
  SleepStats._() {
    try {
      final raw = jsonDecode(Prefs.instance.getStringOrNull(_key) ?? '[]') as List;
      nights = [
        for (final n in raw.whereType<Map>())
          if (n['d'] is int && n['m'] is num) (date: DateTime.fromMillisecondsSinceEpoch(n['d'] as int), minutes: (n['m'] as num).toDouble())
      ];
    } catch (_) {}
  }
  static SleepStats? _shared;
  static SleepStats get shared => _shared ??= SleepStats._();
  static void reset() => _shared = null;

  static const _key = 'sleepStats';
  static const keep = 60;
  /// Nights needed before saying anything.
  static const enough = 5;

  /// Newest first.
  List<({DateTime date, double minutes})> nights = [];

  /// One a night: falling asleep again within 10 hours replaces the earlier one.
  void note({required DateTime start, required DateTime lastActive}) {
    final minutes = lastActive.difference(start).inSeconds / 60;
    if (minutes < 1 || minutes > 6 * 60) return;
    if (nights.isNotEmpty && lastActive.difference(nights.first.date).inHours < 10) nights.removeAt(0);
    nights.insert(0, (date: lastActive, minutes: minutes));
    if (nights.length > keep) nights = nights.sublist(0, keep);
    Prefs.instance.setString(_key, jsonEncode([for (final n in nights) {'d': n.date.millisecondsSinceEpoch, 'm': n.minutes}]));
    notifyListeners();
  }

  void clear() {
    nights = [];
    Prefs.instance.setString(_key, '[]');
    notifyListeners();
  }

  /// The middle of your last 30 nights, in whole minutes; null until there are [enough].
  int? get typicalMinutes => typical([for (final n in nights.take(30)) n.minutes]);
  int? get suggestedTimer => suggest([for (final n in nights.take(30)) n.minutes]);

  static int? typical(List<double> minutes) {
    if (minutes.length < enough) return null;
    final sorted = [...minutes]..sort();
    final mid = sorted.length ~/ 2;
    final median = sorted.length.isOdd ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2;
    return median.round();
  }

  /// The shortest timer choice that runs at least 10 minutes past when you'd fallen asleep on four nights in five.
  static int? suggest(List<double> minutes, {List<int> choices = const [15, 30, 45, 60, 90, 120]}) {
    if (minutes.length < enough) return null;
    final sorted = [...minutes]..sort();
    final p80 = sorted[((sorted.length - 1) * 0.8).round()];
    return choices.firstWhere((c) => c >= p80 + 10, orElse: () => choices.last);
  }

  /// "You usually drift off about 24 minutes in."
  String? get sentence {
    final m = typicalMinutes;
    if (m == null) return null;
    return m < 1 ? null : 'You usually drift off about ${m < 60 ? '$m minutes' : minutesText(m)} in.';
  }
}

/// Remembers the nights you dozed off, so Pillowcast can offer to pick up from there.
class SleepJournal extends ChangeNotifier {
  SleepJournal._() {
    final raw = Prefs.instance.getStringOrNull(_key);
    if (raw == null) return;
    try {
      final now = DateTime.now();
      records = (jsonDecode(raw) as List)
          .whereType<Map>()
          .map((e) => DozeRecord.fromJson(e.cast()))
          .where((r) => now.difference(r.date) < _keepFor)
          .toList();
    } catch (_) {}
  }
  static SleepJournal? _shared;
  static SleepJournal get shared => _shared ??= SleepJournal._();
  /// Tests start over.
  static void reset() => _shared = null;

  static const _key = 'sleepJournal';
  static const _keepFor = Duration(days: 14);
  List<DozeRecord> records = [];

  /// The latest night, for the home screen, until it's dismissed or three days old.
  DozeRecord? get bannerRecord {
    if (records.isEmpty) return null;
    final latest = records.first;
    if (latest.bannerDismissed || DateTime.now().difference(latest.date) > const Duration(days: 3)) return null;
    return latest;
  }

  /// A doze in this video or, for a show, in one of its episodes.
  DozeRecord? recordFor(PlexItem item) => records
      .where((r) =>
          r.item.serverID == item.serverID &&
          (r.item.ratingKey == item.ratingKey || (item.type == 'show' && r.item.showKey == item.ratingKey)))
      .firstOrNull;

  void add(DozeRecord record) {
    records.removeWhere((r) => r.item.id == record.item.id);
    records.insert(0, record);
    if (records.length > 12) records = records.sublist(0, 12);
    _save();
  }

  void update(String id, void Function(DozeRecord) change) {
    final r = records.where((r) => r.id == id).firstOrNull;
    if (r == null) return;
    change(r);
    _save();
  }

  void remove(String id) {
    records.removeWhere((r) => r.id == id);
    _save();
  }

  void _save() {
    Prefs.instance.setString(_key, jsonEncode(records.map((r) => r.toJson()).toList()));
    notifyListeners();
  }

  /// Undoes what playing on while you slept did to your watch history: videos you hadn't seen before
  /// go back to unwatched, and the one you dozed off in resumes where you were last awake.
  Future<void> keepUnwatched(DozeRecord record, PlexServer? Function(String) servers) async {
    for (final slept in record.sleptThrough.where((s) => !s.wasWatched)) {
      try {
        await servers(slept.serverID)?.setWatched(slept.ratingKey, false);
      } catch (_) {}
    }
    final server = servers(record.item.serverID);
    if (server != null) {
      try {
        if (record.itemFinished && !record.item.wasWatched) await server.setWatched(record.item.ratingKey, false);
        await server.setProgress(record.item.ratingKey, record.position);
      } catch (_) {}
    }
    update(record.id, (r) => r.answered = true);
  }
}

class MixShow {
  final String serverID, ratingKey, title;
  final String? thumb;
  MixShow({required this.serverID, required this.ratingKey, required this.title, this.thumb});
  String get id => '$serverID/$ratingKey';
  Map<String, dynamic> toJson() => {'serverID': serverID, 'ratingKey': ratingKey, 'title': title, 'thumb': thumb};
  factory MixShow.fromJson(Map<String, dynamic> j) => MixShow(
        serverID: j['serverID'] as String? ?? '',
        ratingKey: j['ratingKey'] as String? ?? '',
        title: j['title'] as String? ?? '',
        thumb: j['thumb'] as String?,
      );
}

/// Comfort shows to fall asleep to: random episodes, played privately.
class SleepMix extends ChangeNotifier {
  SleepMix._() {
    final raw = Prefs.instance.getStringOrNull(_key);
    if (raw == null) return;
    try {
      shows = (jsonDecode(raw) as List).whereType<Map>().map((e) => MixShow.fromJson(e.cast())).toList();
    } catch (_) {}
  }

  void _loadBlocked() {
    try {
      blocked = {...(jsonDecode(Prefs.instance.getStringOrNull(_blockedKey) ?? '[]') as List).whereType<String>()};
    } catch (_) {}
  }
  static SleepMix? _shared;
  static SleepMix get shared => _shared ??= (SleepMix._().._loadBlocked());
  static void reset() => _shared = null;

  static const _key = 'sleepMixShows';
  List<MixShow> shows = [];

  /// The sleep timer a mix starts with (0: none).
  int get minutes => Prefs.instance.getInt(Prefs.sleepMixMinutes);
  set minutes(int v) {
    Prefs.instance.setInt(Prefs.sleepMixMinutes, v);
    notifyListeners();
  }

  bool contains(PlexItem item) => shows.any((s) => s.serverID == item.serverID && s.ratingKey == item.ratingKey);

  void toggle(PlexItem item) {
    if (item.type != 'show') return;
    if (contains(item)) {
      shows.removeWhere((s) => s.serverID == item.serverID && s.ratingKey == item.ratingKey);
    } else {
      shows.add(MixShow(serverID: item.serverID, ratingKey: item.ratingKey, title: item.title, thumb: item.thumb));
    }
    _save();
  }

  void remove(MixShow show) {
    shows.removeWhere((s) => s.id == show.id);
    _save();
  }

  /// Only episodes already seen: no spoilers, nothing new to stay awake for.
  bool get watchedOnly => Prefs.instance.getBool(Prefs.mixWatchedOnly);
  set watchedOnly(bool v) {
    Prefs.instance.setBool(Prefs.mixWatchedOnly, v);
    notifyListeners();
  }

  /// Episodes (by id) the mix never plays.
  Set<String> blocked = {};
  static const _blockedKey = 'sleepMixBlocked';

  void block(PlexItem episode) => _setBlocked({...blocked, episode.id});
  void clearBlocked() => _setBlocked({});
  void _setBlocked(Set<String> ids) {
    blocked = ids;
    Prefs.instance.setString(_blockedKey, jsonEncode(blocked.toList()));
    notifyListeners();
  }

  /// The episodes of one show the mix may pick from: never a blocked one or the one playing, only watched
  /// ones when [watchedOnly] (unless none are), and not a recent pick while others remain.
  static List<PlexItem> pool(List<PlexItem> episodes,
      {String? current, Iterable<String> recent = const [], Set<String> blocked = const {}, bool watchedOnly = false}) {
    var candidates = episodes.where((e) => e.id != current && !blocked.contains(e.id)).toList();
    if (watchedOnly) {
      final watched = candidates.where((e) => e.isWatched).toList();
      if (watched.isNotEmpty) candidates = watched;
    }
    final fresh = candidates.where((e) => !recent.contains(e.id)).toList();
    return fresh.isEmpty ? candidates : fresh;
  }

  void _save() {
    Prefs.instance.setString(_key, jsonEncode(shows.map((s) => s.toJson()).toList()));
    notifyListeners();
  }
}
