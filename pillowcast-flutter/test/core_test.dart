import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pillowcast/core/bedtime.dart';
import 'package:pillowcast/core/bif.dart';
import 'package:pillowcast/core/links.dart';
import 'package:pillowcast/core/plex_api.dart';
import 'package:pillowcast/core/plex_models.dart';
import 'package:pillowcast/core/prefs.dart';
import 'package:pillowcast/core/recovery.dart';
import 'package:pillowcast/core/sleep_timer.dart';
import 'package:pillowcast/player/player_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs.load();
    SleepJournal.reset();
    SleepMix.reset();
  });

  group('Plex models', () {
    test('an episode with markers, streams and progress', () {
      final item = PlexItem.fromJson({
        'ratingKey': 211,
        'type': 'episode',
        'title': 'The Porch Light',
        'grandparentTitle': 'Sleepy Hollow Lane',
        'index': '3',
        'parentIndex': 1,
        'duration': 40000,
        'viewOffset': 10000,
        'Marker': [
          {'type': 'credits', 'startTimeOffset': 34000, 'endTimeOffset': 40000},
          {'type': 'intro', 'startTimeOffset': 2000, 'endTimeOffset': 8000},
          {'type': 'commercial', 'startTimeOffset': 1, 'endTimeOffset': 2},
          {'type': 'intro', 'startTimeOffset': 9000, 'endTimeOffset': 9000},
        ],
        'Media': {
          'Part': [
            {
              'id': 7,
              'key': '/library/parts/7/file.mkv',
              'indexes': 'sd',
              'Stream': [
                {'id': 1, 'streamType': 1},
                {'id': 2, 'streamType': 2, 'displayTitle': 'English'},
                {'id': 3, 'streamType': 3, 'key': '/library/streams/3', 'language': 'French'},
              ],
            },
          ],
        },
      });
      expect(item.ratingKey, '211');
      expect(item.index, 3);
      expect(item.isPlayable, isTrue);
      expect(item.episodeCode, 'S1 · E3');
      expect(item.progress, closeTo(0.25, 0.001));
      expect(item.markers.map((m) => m.type), ['intro', 'credits']);
      expect(item.markers.first.start, 2);
      expect(item.part!.hasPreviewThumbnails, isTrue);
      expect(item.part!.audioStreams.single.label, 'English');
      expect(item.part!.subtitleStreams.single.isExternal, isTrue);
    });

    test('containers, hubs and server stamping', () {
      final c = PlexContainer.fromJson({
        'MediaContainer': {
          'size': 1,
          'totalSize': 9,
          'Metadata': [
            {'ratingKey': '1', 'type': 'show', 'title': 'A', 'leafCount': 10, 'viewedLeafCount': 4},
            {'type': 'movie', 'title': 'no key: dropped'},
          ],
          'Hub': [
            {'title': 'On Deck', 'hubIdentifier': 'home.ondeck', 'Metadata': []},
          ],
        },
      });
      expect(c.totalSize, 9);
      expect(c.items.single.unwatchedCount, 6);
      expect(c.hubs.single.isContinueWatching, isTrue);
      c.stamp('m1', 'Server');
      expect(c.items.single.id, 'm1/1');
      expect(c.hubs.single.serverName, 'Server');
    });

    test('connections are ranked local first, relay last', () {
      final r = PlexResource.fromJson({
        'name': 'S',
        'provides': 'server,player',
        'clientIdentifier': 'x',
        'connections': [
          {'uri': 'a', 'relay': true},
          {'uri': 'b', 'local': true, 'protocol': 'http'},
          {'uri': 'c', 'local': '1', 'protocol': 'https'},
          {'uri': 'd'},
        ],
      });
      expect(r.isServer, isTrue);
      final sorted = [...r.connections]..sort((a, b) => a.rank.compareTo(b.rank));
      expect(sorted.map((c) => c.uri), ['c', 'b', 'd', 'a']);
    });

    test('time formatting', () {
      expect(formatTime(65), '1:05');
      expect(formatTime(3725), '1:02:05');
      expect(minutesText(1), '1 min');
      expect(minutesText(90), '1 hr 30 min');
    });

    test('query encoding', () {
      expect(encodeQuery([('a b', 'c&d'), ('x', 'y')]), 'a+b=c%26d&x=y');
    });

    test('home users from the old XML endpoint', () {
      final users = xmlElements('<MediaContainer><User id="5" uuid="abc" title="Kid &amp; Co" protected="1"/></MediaContainer>', 'User')
          .map(PlexHomeUser.fromJson)
          .toList();
      expect(users.single.id, 5);
      expect(users.single.title, 'Kid & Co');
      expect(users.single.isProtected, isTrue);
    });
  });

  test('a stream counts as stalled only after 20 seconds in a row', () {
    final watch = StallWatch();
    final start = DateTime(2026);
    bool at(int seconds, {bool stalled = true}) => watch.update(stalled: stalled, now: start.add(Duration(seconds: seconds)));
    expect(at(0), isFalse);
    expect(at(19), isFalse);
    expect(at(19, stalled: false), isFalse);
    expect(at(20), isFalse);
    expect(at(39), isFalse);
    expect(at(40), isTrue);
    // Then it starts counting again.
    expect(at(41), isFalse);
    watch.reset();
    expect(at(62), isFalse);
    expect(at(82), isTrue);
  });

  test('Recovery waits longer each time, then gives up', () {
    final r = Recovery();
    final t = DateTime(2026);
    DateTime at(int s) => t.add(Duration(seconds: s));
    expect([for (final s in [0, 1, 5, 10, 20, 40]) r.next(at(s))!.inSeconds], [0, 2, 4, 8, 15, 15]);
    expect(r.next(at(200)), isNull);
    expect(r.isActive, isFalse);
    expect(r.next(at(300)), Duration.zero);
    r.recovered(at(301));
    expect(r.next(at(305))!.inSeconds, 2); // lost again at once
    r.recovered(at(310));
    expect(r.next(at(400)), Duration.zero);
    // Only tries the server answered say something about the file.
    expect([for (var i = 0; i < 4; i++) r.openedInVain()], [false, false, false, true]);
    r.stop();
    expect(r.openedInVain(), isFalse);
  });

  test('a dropped stream is not the end of the video', () {
    expect(endedEarly(position: 600, duration: 1400), isTrue);
    expect(endedEarly(position: 1390, duration: 1400), isFalse);
    expect(endedEarly(position: 7100, duration: 7200), isFalse); // within 2%
    expect(endedEarly(position: 601, duration: 1400, lastEarlyEnd: 600), isFalse); // the file really stops there
    expect(endedEarly(position: 10, duration: 0), isFalse);
  });

  test('SleepWatch notices the clock jumping', () {
    var woke = 0;
    final w = SleepWatch(() => woke++);
    final t = DateTime(2026);
    w.look(t);
    w.look(t.add(const Duration(seconds: 2)));
    expect(woke, 0);
    w.look(t.add(const Duration(hours: 7)));
    expect(woke, 1);
    w.dispose();
  });

  group('Shortcut links', () {
    ShortcutLink? parse(String s) => ShortcutLink.parse(Uri.parse(s));

    test('play a show with a sleep timer', () {
      final l = parse('pillowcast://play?show=Friends&sleep=45') as LinkPlay;
      expect(l.query, 'Friends');
      expect(l.showsOnly, isTrue);
      expect(l.isPrivate, isFalse);
      expect(l.sleep, const SleepMinutes(45));
    });

    test('play a title privately', () {
      final l = parse('pillowcast://watch?title=Heat&private') as LinkPlay;
      expect(l.showsOnly, isFalse);
      expect(l.isPrivate, isTrue);
    });

    test('sleep commands', () {
      expect((parse('pillowcast://sleep?minutes=30') as LinkSleep).command, const SleepMinutes(30));
      expect((parse('pillowcast://sleep?minutes=99999') as LinkSleep).command, const SleepMinutes(1440));
      expect((parse('pillowcast://sleep?minutes=0') as LinkSleep).command, const SleepOff());
      expect((parse('pillowcast://sleep?episodes=2') as LinkSleep).command, const SleepAfterEpisodes(2));
      expect((parse('pillowcast://timer?end') as LinkSleep).command, const SleepAfterEpisodes(0));
      expect((parse('pillowcast://sleep?off') as LinkSleep).command, const SleepOff());
      expect(parse('pillowcast://sleep'), isNull);
    });

    test('transport and mix', () {
      expect(parse('pillowcast://pause'), isA<LinkPause>());
      expect(parse('pillowcast://resume'), isA<LinkResume>());
      expect(parse('pillowcast://play-pause'), isA<LinkToggle>());
      expect((parse('pillowcast://mix?sleep=60') as LinkMix).minutes, 60);
      expect((parse('PILLOWCAST://SleepMix') as LinkMix).minutes, isNull);
      expect(parse('https://example.com/play?show=x'), isNull);
      expect(parse('pillowcast://play'), isNull);
    });
  });

  group('Sleep timer', () {
    test('counts down only while playing, then fires', () {
      final t = SleepTimer(tick: const Duration(hours: 1));
      var fired = 0;
      var playing = true;
      t.isCounting = () => playing;
      t.onFire = () => fired++;
      t.start(1);
      expect(t.mode, SleepMode.countdown);
      expect(t.shortLabel, '1:00');
      t.advance(30);
      playing = false;
      t.advance(30);
      expect(t.remaining, 30);
      playing = true;
      t.extend(1);
      expect(t.remaining, 90);
      t.advance(90);
      expect(fired, 1);
      expect(t.isActive, isFalse);
      t.dispose();
    });

    test('after N more episodes', () {
      final t = SleepTimer();
      t.startEndOfItem(2);
      expect(t.shortLabel, '+2');
      expect(t.itemEnded(), isFalse);
      expect(t.itemEnded(), isFalse);
      expect(t.endOfItemLabel, 'Sleeping after this video');
      expect(t.itemEnded(), isTrue);
      expect(t.isActive, isFalse);
      expect(t.itemEnded(), isFalse);
      t.dispose();
    });

    test('the fade length comes from Settings, and starting the timer is announced', () async {
      expect(SleepTimer.fadeDuration, 180);
      Prefs.instance.setInt(Prefs.sleepFadeMinutes, 10);
      expect(SleepTimer.fadeDuration, 600);
      final t = SleepTimer(tick: const Duration(hours: 1));
      var starts = 0;
      t.onStart = () => starts++;
      t.start(30);
      t.startEndOfItem(1);
      t.extend(SleepTimer.snoozeMinutes); // From "stop after", this starts a countdown.
      expect(starts, 3);
      expect(t.remaining, SleepTimer.snoozeMinutes * 60);
      t.extend(SleepTimer.snoozeMinutes); // Adding to a countdown isn't a new start.
      expect(starts, 3);
      expect(t.remaining, 2 * SleepTimer.snoozeMinutes * 60);
      t.dispose();
    });

    test('link commands drive the timer', () {
      final t = SleepTimer();
      const SleepMinutes(20).apply(t);
      expect(t.chosenMinutes, 20);
      const SleepAfterEpisodes(1).apply(t);
      expect(t.mode, SleepMode.endOfItem);
      const SleepOff().apply(t);
      expect(t.mode, SleepMode.off);
      t.dispose();
    });
  });

  group('Preview thumbnails', () {
    Uint8List bif(List<List<int>> frames, {int interval = 2000}) {
      final header = ByteData(64 + (frames.length + 1) * 8);
      const magic = [0x89, 0x42, 0x49, 0x46, 0x0D, 0x0A, 0x1A, 0x0A];
      for (var i = 0; i < 8; i++) {
        header.setUint8(i, magic[i]);
      }
      header.setUint32(12, frames.length, Endian.little);
      header.setUint32(16, interval, Endian.little);
      var offset = header.lengthInBytes;
      for (var i = 0; i < frames.length; i++) {
        header.setUint32(64 + i * 8, i, Endian.little);
        header.setUint32(64 + i * 8 + 4, offset, Endian.little);
        offset += frames[i].length;
      }
      header.setUint32(64 + frames.length * 8, 0xFFFFFFFF, Endian.little);
      header.setUint32(64 + frames.length * 8 + 4, offset, Endian.little);
      return Uint8List.fromList([...header.buffer.asUint8List(), for (final f in frames) ...f]);
    }

    test('finds the frame for a time', () {
      final p = PreviewThumbnails.parse(bif([
        [1, 1],
        [2, 2, 2],
        [3],
      ]))!;
      expect(p.count, 3);
      expect(p.times, [0, 2, 4]);
      expect(p.frameAt(0), [1, 1]);
      expect(p.frameAt(3.9), [2, 2, 2]);
      expect(p.frameAt(100), [3]);
    });

    test('rejects other files', () {
      expect(PreviewThumbnails.parse(Uint8List(100)), isNull);
      expect(PreviewThumbnails.parse(Uint8List(3)), isNull);
    });
  });

  group('Bedtime', () {
    JournalItem ep(int n, {String show = 'Lane'}) =>
        JournalItem(serverID: 's', ratingKey: '$n', title: show, season: 1, episode: n);

    test('what you slept through, in words', () {
      DozeRecord r(List<JournalItem> slept) => DozeRecord(date: DateTime(2026, 1, 1), item: ep(1), position: 10, sleptThrough: slept);
      expect(r([ep(4)]).sleptSummary, 'episode 4');
      expect(r([ep(4), ep(5), ep(6)]).sleptSummary, 'episodes 4–6');
      expect(r([ep(4), ep(6)]).sleptSummary, 'episodes 4, 6');
      expect(r([ep(4), ep(5, show: 'Other')]).sleptSummary, 'the next 2 videos');
    });

    test('when it happened', () {
      final now = DateTime(2026, 3, 12, 9); // a Thursday morning
      DozeRecord at(DateTime d) => DozeRecord(date: d, item: ep(1), position: 0);
      expect(at(DateTime(2026, 3, 12, 1)).whenText(now), 'last night');
      expect(at(DateTime(2026, 3, 11, 23)).whenText(now), 'last night');
      expect(at(DateTime(2026, 3, 11, 14)).whenText(now), 'yesterday');
      expect(at(DateTime(2026, 3, 10, 23)).whenText(now), 'on Tuesday');
    });

    test('the journal survives a restart', () async {
      final record = DozeRecord(date: DateTime.now(), item: ep(2), position: 42, sleptThrough: [ep(3)]);
      SleepJournal.shared.add(record);
      SleepJournal.reset();
      final again = SleepJournal.shared.records.single;
      expect(again.position, 42);
      expect(again.sleptThrough.single.episode, 3);
      expect(again.needsAnswer, isTrue);
      expect(SleepJournal.shared.bannerRecord?.id, record.id);
    });

    test('Sleep Mix shows are remembered', () {
      final show = PlexItem.fromJson({'ratingKey': '200', 'type': 'show', 'title': 'Lane'})..serverID = 's';
      SleepMix.shared.toggle(show);
      SleepMix.reset();
      expect(SleepMix.shared.shows.single.title, 'Lane');
      SleepMix.shared.toggle(show);
      expect(SleepMix.shared.shows, isEmpty);
    });
  });

  test('hardware decoding failures are not playback failures', () {
    for (final m in [
      'Failed to allocate AVHWDeviceContext.',
      'AVHWFramesContext: Could not create the surfaces',
      'h264: Failed setup for format dxva2_vld: hwaccel initialisation returned error.',
      'AVHWDeviceContext: Cannot load nvcuda.dll',
      'Failed to create file cache.',
    ]) {
      expect(PlayerController.isHardwareDecodingNoise(m), isTrue, reason: m);
    }
    for (final m in ['Failed to open http://server/file.mkv.', 'Failed to recognize file format.', 'tcp: Connection refused']) {
      expect(PlayerController.isHardwareDecodingNoise(m), isFalse, reason: m);
    }
  });

  group('Go to Sleep', () {
    PlexItem episode() => PlexItem.fromJson({
          'ratingKey': 77,
          'type': 'episode',
          'title': 'Pilot',
          'grandparentTitle': 'Night Shift',
          'parentIndex': 2,
          'index': 4,
        })
          ..serverID = 'srv';

    test('plays the Sleep Mix when it has shows', () {
      final plan = GoToSleep.plan(continueWatching: [episode()], mixCount: 3, minutes: 45, dims: true)!;
      final r = plan.request;
      expect(r.sleepMix, isTrue);
      expect(r.isPrivate, isTrue);
      expect(r.sleepMinutes, 45);
      expect(r.startDimmed, isTrue);
      expect(plan.summary, 'Your Sleep Mix (3 shows) · 45-minute sleep timer · screen dimmed');
    });

    test('falls back to what you were last watching', () {
      final plan = GoToSleep.plan(continueWatching: [episode()], mixCount: 0, minutes: 0, dims: false)!;
      final r = plan.request;
      expect(r.sleepMix, isFalse);
      expect(r.ratingKey, '77');
      expect(r.serverID, 'srv');
      expect(r.sleepMinutes, isNull);
      expect(r.startDimmed, isFalse);
      expect(plan.summary, 'Night Shift S2 E4 · no sleep timer');
    });

    test('nothing to start', () {
      expect(GoToSleep.plan(continueWatching: const [], mixCount: 0, minutes: 60, dims: false), isNull);
    });

    test('defaults', () {
      expect(Prefs.instance.getInt(Prefs.goToSleepMinutes), 60);
      expect(Prefs.instance.getBool(Prefs.goToSleepDims), isFalse);
    });
  });

  group('Auto-skip', () {
    PlexMarker marker(String type) =>
        PlexMarker.fromJson({'id': 1, 'type': type, 'startTimeOffset': 1000, 'endTimeOffset': 9000, 'final': type == 'credits'});

    test('intros and credits skip by default', () {
      expect(Prefs.instance.getBool(Prefs.autoSkipIntro), isTrue);
      expect(Prefs.instance.getBool(Prefs.autoSkipCredits), isTrue);
    });

    test('intros', () {
      final intro = marker('intro');
      expect(autoSkipAction(intro, skipIntros: true, skipCredits: false, skipGoesToNext: false, nextWouldPlay: false), AutoSkip.skip);
      expect(autoSkipAction(intro, skipIntros: false, skipCredits: true, skipGoesToNext: false, nextWouldPlay: true), AutoSkip.none);
    });

    test('credits go on to the next episode only when it would play anyway', () {
      final credits = marker('credits');
      expect(autoSkipAction(credits, skipIntros: true, skipCredits: true, skipGoesToNext: true, nextWouldPlay: true), AutoSkip.skip);
      expect(autoSkipAction(credits, skipIntros: true, skipCredits: true, skipGoesToNext: true, nextWouldPlay: false), AutoSkip.toMarkerEnd);
      expect(autoSkipAction(credits, skipIntros: true, skipCredits: true, skipGoesToNext: false, nextWouldPlay: false), AutoSkip.skip);
      expect(autoSkipAction(credits, skipIntros: true, skipCredits: false, skipGoesToNext: true, nextWouldPlay: true), AutoSkip.none);
    });
  });

  group('Smarter Sleep Mix', () {
    PlexItem ep(String key, {bool watched = false}) =>
        PlexItem.fromJson({'ratingKey': key, 'key': '/library/metadata/$key', 'type': 'episode', 'title': 'E$key', if (watched) 'viewCount': 1});
    final eps = [ep('1', watched: true), ep('2'), ep('3', watched: true), ep('4', watched: true)];
    List<String> keys(List<PlexItem> l) => [for (final e in l) e.ratingKey];

    test('only watched episodes, unless there are none', () {
      expect(keys(SleepMix.pool(eps, watchedOnly: true)), ['1', '3', '4']);
      expect(keys(SleepMix.pool([ep('5'), ep('6')], watchedOnly: true)), ['5', '6']);
      expect(keys(SleepMix.pool(eps)), ['1', '2', '3', '4']);
    });

    test('never a blocked episode or the one playing; recent picks last', () {
      final pool = SleepMix.pool(eps, current: eps[0].id, blocked: {eps[2].id}, watchedOnly: true);
      expect(keys(pool), ['4']);
      expect(keys(SleepMix.pool(eps, recent: [eps[1].id, eps[2].id])), ['1', '4']);
      expect(keys(SleepMix.pool(eps, recent: [for (final e in eps) e.id])), ['1', '2', '3', '4']);
    });

    test('blocking is saved', () {
      SleepMix.shared.block(eps[1]);
      SleepMix.reset();
      expect(SleepMix.shared.blocked, {eps[1].id});
      SleepMix.shared.clearBlocked();
      SleepMix.reset();
      expect(SleepMix.shared.blocked, isEmpty);
      expect(SleepMix.shared.watchedOnly, isTrue);
    });
  });

  group('Sleep stats', () {
    test('nothing until five nights', () {
      expect(SleepStats.typical([20, 25, 30, 22]), isNull);
      expect(SleepStats.suggest([20, 25, 30, 22]), isNull);
    });

    test('typical time and a timer that covers most nights', () {
      final nights = <double>[24, 18, 31, 22, 27, 40, 20];
      expect(SleepStats.typical(nights), 24);
      // Four nights in five fall asleep by 31 minutes: 31 + 10 → 45.
      expect(SleepStats.suggest(nights), 45);
      expect(SleepStats.suggest([100.0, 110, 115, 120, 130]), 120);
      expect(SleepStats.suggest([3.0, 4, 5, 2, 4]), 15);
    });

    test('one record a night, saved', () {
      final stats = SleepStats.shared..clear();
      final night = DateTime(2026, 12, 1, 23);
      stats.note(start: night, lastActive: night.add(const Duration(minutes: 20)));
      stats.note(start: night.add(const Duration(minutes: 50)), lastActive: night.add(const Duration(minutes: 80)));
      stats.note(start: night.add(const Duration(days: 1)), lastActive: night.add(const Duration(days: 1, minutes: 25)));
      stats.note(start: night, lastActive: night.add(const Duration(seconds: 20))); // too short to count
      SleepStats.reset();
      expect([for (final n in SleepStats.shared.nights) n.minutes], [25, 30]);
      for (var i = 2; i < 5; i++) {
        SleepStats.shared.note(start: night.add(Duration(days: i)), lastActive: night.add(Duration(days: i, minutes: 20 + i)));
      }
      expect(SleepStats.shared.sentence, 'You usually drift off about 24 minutes in.');
      SleepStats.shared.clear();
    });
  });
}
