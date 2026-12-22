import 'package:flutter_test/flutter_test.dart';
import 'package:pillowcast/core/bedtime.dart';
import 'package:pillowcast/core/manage.dart';
import 'package:pillowcast/core/plex_api.dart';
import 'package:pillowcast/core/plex_models.dart';
import 'package:pillowcast/core/prefs.dart';
import 'package:pillowcast/state/app_model.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_plex.dart';

void main() {
  late FakePlex fake;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs.load();
    SecretStore.inMemory = true;
    await SecretStore().delete('plex-user-token');
    SleepJournal.reset();
    fake = await FakePlex.start();
    PlexIdentity.plexTv = fake.base;
    PlexIdentity.appPlexTv = fake.base;
  });

  tearDown(() => fake.close());

  /// The PIN is checked every 2 seconds.
  Future<void> approved(AppModel app) async {
    for (var i = 0; i < 100 && app.phase == Phase.awaitingApproval; i++) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
  }

  Future<AppModel> signedIn() async {
    final opened = <Uri>[];
    final app = AppModel(openBrowser: (u) async => opened.add(u));
    await app.signIn();
    expect(opened.single.toString(), contains('code=longstrongcode'));
    await approved(app);
    expect(await app.waitUntilReady(timeout: const Duration(seconds: 15)), isTrue);
    return app;
  }

  test('signs in with a PIN, finds the server and its video libraries', () async {
    final app = await signedIn();
    expect(app.phase, Phase.ready);
    expect(app.user?.displayName, 'Test Sleeper');
    expect(app.servers.single.name, FakePlex.serverName); // the TV player is not a server
    expect(app.libraries.map((l) => l.title), containsAll(['Movies', 'TV Shows']));
    app.dispose();
  });

  test('the sign-in is remembered', () async {
    (await signedIn()).dispose();
    final again = AppModel();
    await again.bootstrap();
    expect(await again.waitUntilReady(timeout: const Duration(seconds: 15)), isTrue);
    expect(fake.count('/api/v2/pins'), 2); // created once and checked once: no second sign-in
    again.dispose();
  });

  test('TV sign-in shows a short code for plex.tv/link', () async {
    fake.approveOnCheck = 100;
    final app = AppModel(openBrowser: (_) async => fail('a TV has no browser'));
    await app.signIn(tv: true);
    expect(app.phase, Phase.awaitingApproval);
    expect(app.linkCode, 'ZZZZ');
    app.cancelSignIn();
    expect(app.phase, Phase.signedOut);
    app.dispose();
  });

  test('browsing: home, libraries, shows, search, playlists', () async {
    final app = await signedIn();
    final s = app.server!;
    final hubs = await s.homeHubs();
    expect(hubs.first.isContinueWatching, isTrue);
    expect(hubs.first.items.single.title, 'Crickets');

    final (shows, total) = await s.libraryItems('2');
    expect(shows.single.title, 'Sleepy Hollow Lane');
    expect(total, 1);
    final seasons = await s.children('200');
    expect(seasons.single.title, 'Season 1');
    final episodes = await s.children('201');
    expect(episodes.length, 3);
    expect((await s.metadata('211')).markers.length, 2);

    expect((await s.search('harbor')).single.title, 'The Quiet Harbor');
    expect((await s.playlists()).single.title, 'Wind Down');
    expect((await s.playlistItems('300')).length, 2);
    expect((await s.itemsWithActor('1', 501)).length, 2);
    app.dispose();
  });

  test('Play on a show resumes the episode in progress', () async {
    final app = await signedIn();
    final show = (await app.server!.metadata('200'));
    final request = await app.requestFor(show);
    expect(request?.ratingKey, '212');

    fake.offsets.clear();
    fake.watched.add('211');
    expect((await app.requestFor(show))?.ratingKey, '212'); // first unwatched

    final playlist = await app.server!.metadata('300');
    final fromPlaylist = await app.requestFor(playlist);
    expect(fromPlaylist?.ratingKey, '100');
    expect(fromPlaylist?.playlistKey, '300');
    app.dispose();
  });

  test('links find shows and titles', () async {
    final app = await signedIn();
    expect((await app.findForShortcut('sleepy hollow lane', showsOnly: true))?.ratingKey, '212');
    expect((await app.findForShortcut('Moonlight', showsOnly: false))?.ratingKey, '100');
    expect(await app.findForShortcut('Moonlight', showsOnly: true), isNull);
    app.dispose();
  });

  test('a server you own: its settings can be read and changed', () async {
    final app = await signedIn();
    final s = app.server!;
    expect(s.owned, isTrue);
    final settings = await s.settings();
    expect(settings.map((x) => x.id), ['FriendlyName', 'allowMediaDeletion', 'ScannerLowPriority', 'TranscoderQuality']); // not the hidden one
    final deletion = settings[1], quality = settings[3];
    expect(deletion.isOn, isTrue);
    expect(settings[2].advanced, isTrue);
    expect(quality.value, '0');
    expect(quality.options.last, ('2', 'Prefer higher quality'));
    expect(quality.accepts('fast'), isFalse);
    await s.changeSetting(quality.id, '2');
    await s.changeSetting('FriendlyName', 'Attic & Co');
    expect((await s.settings()).last.value, '2');
    expect(fake.prefs['FriendlyName'], 'Attic & Co');

    final playing = (await s.sessions()).single;
    expect((playing.title, playing.user, playing.player, playing.state), ('Sleepy Hollow Lane · Crickets', 'Robin', 'Bedroom TV', 'paused'));
    await s.stopSession(playing.sessionID!, 'Bedtime');
    expect(fake.count('GET /status/sessions/terminate?sessionId=abc'), 1);
    app.dispose();
  });

  test('a server you own: rename, delete, scan', () async {
    final app = await signedIn();
    final s = app.server!;
    final harbor = await s.metadata('101');
    await s.edit(harbor, title: 'The Loud Harbor', summary: 'Now with gulls.');
    expect((await s.metadata('101')).title, 'The Loud Harbor');
    // An item from a list that doesn't say which library it's in.
    await s.edit(PlexItem(ratingKey: '211', type: 'episode', title: 'x'), title: 'Porch', summary: '');
    expect(fake.count('PUT /library/sections/2/all?type=4&id=211'), 1);
    await s.edit(await s.metadata('300'), title: 'Winding Down', summary: '');
    expect((await s.playlists()).single.title, 'Winding Down');

    expect(harbor.deleteWarning, contains('/media/101.mp4'));
    expect((await s.metadata('200')).deleteWarning, contains('all 3 episode files'));
    expect((await s.metadata('300')).deleteWarning, contains('stay in your library'));

    fake.prefs['allowMediaDeletion'] = 'false';
    await expectLater(s.delete(harbor), throwsA(predicate((e) => '$e'.contains('Allow media deletion'))));
    expect(fake.deleted, isEmpty);
    fake.prefs['allowMediaDeletion'] = 'true';
    await s.delete(harbor);
    expect((await s.libraryItems('1')).$1.map((m) => m.ratingKey), ['100']);

    await s.scan('1');
    await s.scan('1', everything: true);
    await s.emptyTrash('1');
    await s.refreshMetadata('100');
    expect(fake.requests.reversed.take(4).toList().reversed, [
      'GET /library/sections/1/refresh',
      'GET /library/sections/1/refresh?force=1',
      'PUT /library/sections/1/emptyTrash',
      'PUT /library/metadata/100/refresh',
    ]);
    app.dispose();
  });

  test('watched state and position reports reach the server', () async {
    final app = await signedIn();
    final movie = await app.server!.metadata('101');
    await app.setWatched(movie, true);
    expect(fake.scrobbled, ['101']);
    await app.setWatched(movie, false);
    expect(fake.unscrobbled, ['101']);
    await app.server!.reportTimeline('101', 'playing', 5000, 40000, 'sess');
    expect(fake.timelines.single['state'], 'playing');
    expect(fake.offsets['101'], 5000);
    app.dispose();
  });

  test('Plex Home profiles, with and without a PIN', () async {
    final app = await signedIn();
    await app.loadProfiles();
    expect(app.profiles.map((p) => p.title), ['Test Sleeper', 'Kids']);
    final kids = app.profiles.last;
    await expectLater(app.switchProfile(kids, '0000'), throwsA(isA<PlexException>()));
    await app.switchProfile(kids, '1234');
    expect(await app.waitUntilReady(timeout: const Duration(seconds: 15)), isTrue);
    expect(app.activeProfile?.title, 'Kids');
    expect(fake.requests.last, isNot(contains('account-token')));
    app.dispose();
  });

  test('a server that stops answering shows as offline', () async {
    final app = await signedIn();
    await fake.close();
    await app.reconnect(FakePlex.machineID);
    expect(app.servers.single.isOnline, isFalse);
    expect(app.servers.single.error, isNotNull);
    app.dispose();
  });

  test('signing out forgets the account', () async {
    final app = await signedIn();
    await app.signOut();
    expect(app.phase, Phase.signedOut);
    expect(await SecretStore().read('plex-user-token'), isNull);
    app.dispose();
  });
}
