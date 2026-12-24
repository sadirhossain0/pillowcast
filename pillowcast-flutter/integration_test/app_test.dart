// The whole app against a fake Plex server: sign in, browse, play real video, the sleep timer,
// "Still watching?", up next, links, and stopping at the end of an episode.
//
//   flutter test integration_test -d linux|windows|<android device>
//   flutter drive --driver test_driver/integration_test.dart --target integration_test/app_test.dart   (saves screenshots)
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:pillowcast/core/platform.dart';
import 'package:pillowcast/core/plex_api.dart';
import 'package:pillowcast/core/plex_models.dart';
import 'package:pillowcast/core/prefs.dart';
import 'package:pillowcast/core/sleep_timer.dart';
import 'package:pillowcast/main.dart';
import 'package:pillowcast/player/activity.dart';
import 'package:pillowcast/player/background_playback.dart';
import 'package:pillowcast/player/player_controller.dart';
import 'package:pillowcast/player/window_modes.dart';
import 'package:pillowcast/state/app_model.dart';
import 'package:pillowcast/state/link_runner.dart';
import 'package:pillowcast/ui/manage.dart';
import 'package:pillowcast/ui/nav.dart';
import 'package:pillowcast/ui/theme.dart';
import 'package:pillowcast/ui/widgets.dart';

import '../test/support/fake_plex.dart';

final _root = GlobalKey();
late FakePlex fake;
final _shots = <String, String>{};

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    MediaKit.ensureInitialized();
    await Prefs.load();
    await Prefs.instance.clear();
    // CI's Windows machines have no graphics card.
    if (Platform.isWindows && Platform.environment['CI'] != null) Prefs.instance.setBool(Prefs.hardwareVideo, false);
    // There's no sound card in CI. mpv's stand-in keeps time like a real one.
    if (Platform.isLinux) PlayerController.soundOutput = 'null';
    SecretStore.inMemory = true;
    await DevicePlatform.init();
    await WindowModes.initDesktop();
    fake = await FakePlex.start();
    PlexIdentity.plexTv = fake.base;
    PlexIdentity.appPlexTv = fake.base;
  });

  tearDownAll(() => fake.close());

  testWidgets('sign in, browse, play, and fall asleep', (tester) async {
    final app = AppModel(openBrowser: (_) async {});
    await tester.pumpWidget(RepaintBoundary(key: _root, child: PillowcastApp(app: app, listenForLinks: false)));

    // ---- Sign in
    await pumpUntil(tester, () => find.text('Sign in with Plex').evaluate().isNotEmpty, 'the sign-in screen');
    await shot(tester, '1-sign-in');
    await tester.tap(find.text('Sign in with Plex'));
    await pumpUntil(tester, () => app.phase == Phase.ready, 'signing in', timeout: 30);

    // ---- Bedtime setup, once after signing in
    await pumpUntil(tester, () => find.text('Set up bedtime').evaluate().isNotEmpty, 'the bedtime setup');
    await settle(tester);
    await shot(tester, '1b-bedtime-setup');
    await tester.tap(find.text('Start Go to Sleep with the screen dimmed'));
    await tester.pump();
    expect(Prefs.instance.getBool(Prefs.goToSleepDims), isTrue);
    await tester.tap(find.text('Done'));
    await pumpUntil(tester, () => find.text('Set up bedtime').evaluate().isEmpty, 'closing the bedtime setup');

    // ---- Home
    await pumpUntil(tester, () => find.text('Continue Watching').evaluate().isNotEmpty, 'the home screen');
    await settle(tester);
    await shot(tester, '2-home');

    // ---- The other two looks, with the same places in them
    for (final look in [Look.topTen, Look.ember, Look.sidebar]) {
      Prefs.instance.setString(Prefs.look, look.name);
      await tester.pump();
      expect(AppTheme.look, look);
      final first = look == Look.sidebar ? 'Continue Watching' : 'More Info';
      await pumpUntil(tester, () => find.text(first).evaluate().isNotEmpty, 'Home in the ${look.title} look');
      await settle(tester);
      if (look != Look.sidebar) await shot(tester, '2-home-${look.name}');
      if (look == Look.topTen) {
        await tester.dragUntilVisible(find.text('Your Top 3'), find.byType(RefreshIndicator), const Offset(0, -150));
        await settle(tester);
        await shot(tester, '2-home-topTen-row');
      }
      final phone = find.byType(NavigationBar).evaluate().isNotEmpty;
      for (final page in ['Sleep Mix', phone ? 'Library' : 'Playlists', 'Home']) {
        if (!phone) await tester.ensureVisible(find.text(page).first);
        await tester.pump();
        await tester.tap(find.text(page).hitTestable().first);
        await settle(tester);
        expect(tester.takeException(), isNull);
      }
    }

    // ---- A show
    // Its poster, in the Recently Added TV row.
    await tester.dragUntilVisible(find.text('Recently Added TV'), find.byType(RefreshIndicator), const Offset(0, -250));
    await settle(tester);
    final poster = find.ancestor(of: find.text('Sleepy Hollow Lane').last, matching: find.byType(PosterCard));
    await tester.ensureVisible(poster);
    await settle(tester);
    await tester.tap(poster);
    // Only the show page has the Sleep Mix button (the home banner has Resume too).
    await pumpUntil(tester, () => find.textContaining(RegExp(r'^(Add to|In) Sleep Mix$')).evaluate().isNotEmpty, 'the show page');
    final play = find.textContaining(RegExp(r'^(Resume|Play Next Episode)$'));
    await settle(tester);
    await shot(tester, '3-detail');

    // ---- Managing it, as the server's owner
    final manage = find.text('Manage');
    await Scrollable.ensureVisible(tester.element(manage), alignment: 0.5);
    await settle(tester);
    await tester.tap(manage);
    await pumpUntil(tester, () => find.text('Delete…').evaluate().isNotEmpty, 'the Manage menu');
    await tester.tap(find.text('Delete…'));
    await pumpUntil(tester, () => find.textContaining('all 3 episode files').evaluate().isNotEmpty, 'the delete warning');
    await settle(tester);
    await shot(tester, '3b-delete');
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(fake.deleted, isEmpty);

    await tester.tap(manage);
    await pumpUntil(tester, () => find.text('Edit Title and Summary').evaluate().isNotEmpty, 'the Manage menu again');
    await tester.tap(find.text('Edit Title and Summary'));
    await pumpUntil(tester, () => find.text('Save').evaluate().isNotEmpty, 'the edit dialog');
    await settle(tester);
    await shot(tester, '3c-edit');
    await tester.tap(find.text('Save'));
    await pumpUntil(tester, () => fake.edits.containsKey('200'), 'saving the edit');
    await pumpUntil(tester, () => find.text('Save').evaluate().isEmpty, 'closing the edit dialog');

    navigatorKey.currentState!.push(fadeRoute<void>(ServerSettingsScreen(server: app.server!)));
    await pumpUntil(tester, () => find.text('Allow media deletion').evaluate().isNotEmpty, 'the server settings');
    await settle(tester);
    await shot(tester, '3d-server-settings');
    await tester.tap(find.text('Allow media deletion'));
    await pumpUntil(tester, () => fake.prefs['allowMediaDeletion'] == 'false', 'changing a server setting');
    navigatorKey.currentState!.pop();
    await settle(tester);
    // To the middle: at the top of a short screen it would be under the title bar.
    await Scrollable.ensureVisible(tester.element(play.first), alignment: 0.5);
    await settle(tester);

    // ---- Play: episode 2 resumes at 0:12
    await tester.tap(play.first);
    await pumpUntil(tester, () => (PlayerRegistry.current?.isPlaying ?? false) && PlayerRegistry.current!.currentTime > 13,
        'episode 2 playing from where it was left', timeout: 40);
    final c = PlayerRegistry.current!;
    expect(c.item?.ratingKey, '212');
    expect(c.duration, closeTo(40, 1.5));
    expect(c.nextItem?.ratingKey, '213');
    await pumpUntil(tester, () => fake.timelines.any((t) => t['ratingKey'] == '212' && t['state'] == 'playing'),
        'a position report', timeout: 15);
    await shot(tester, '4-player');

    // ---- Sleep timer, from the controls
    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(find.byType(Scaffold).last));
    await mouse.moveBy(const Offset(10, 10));
    await tester.pump(const Duration(milliseconds: 300));
    if (!DevicePlatform.isTV) {
      await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    } else {
      await tester.tap(find.byTooltip('Sleep timer (T)'));
    }
    await pumpUntil(tester, () => find.text('SLEEP IN').evaluate().isNotEmpty, 'the sleep timer menu');
    await settle(tester);
    await shot(tester, '5-sleep-timer');
    await tester.tap(find.text(minutesText(15)));
    await pumpUntil(tester, () => c.sleepTimer.chosenMinutes == 15, 'a 15-minute sleep timer');
    await mouse.removePointer();

    // ---- …and from a pillowcast:// link
    final runner = LinkRunner(app);
    await runner.run(Uri.parse('pillowcast://sleep?minutes=30'));
    await tester.pump();
    expect(c.sleepTimer.chosenMinutes, 30);
    await runner.run(Uri.parse('pillowcast://pause'));
    await pumpUntil(tester, () => !c.isPlaying, 'a pause link');
    await runner.run(Uri.parse('pillowcast://toggle'));
    await pumpUntil(tester, () => c.isPlaying, 'a toggle link');

    // ---- Resuming after a long pause: Plex has dropped the stream by then, so it needs a new one
    await pumpUntil(tester, () => !c.isBuffering, 'playing again');
    c.pause();
    await pumpUntil(tester, () => !c.isPlaying, 'pausing');
    await tester.pump(const Duration(milliseconds: 600));
    if (!DevicePlatform.isTV) {
      // Buttons act at once, rather than waiting to see whether it's a double tap…
      final before = c.currentTime;
      await tester.tap(find.byIcon(Icons.replay_10_rounded).first);
      final skippedTo = c.currentTime;
      expect(skippedTo, closeTo(before - 10, 0.5));
      // …and the time stays where you skipped to, without jumping back first.
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        expect(c.currentTime, closeTo(skippedTo, 2));
      }
    }
    final pausedPosition = c.currentTime;
    final opened = fake.count('/library/parts/2120/file.mp4');
    final usualPause = PlayerController.reconnectAfterPause;
    PlayerController.reconnectAfterPause = Duration.zero;
    c.play();
    PlayerController.reconnectAfterPause = usualPause;
    await pumpUntil(tester, () => fake.count('/library/parts/2120/file.mp4') > opened, 'a new stream after a long pause');
    await pumpUntil(tester, () => c.isPlaying && c.currentTime > pausedPosition + 0.5, 'playing on after a long pause', timeout: 30);
    expect(c.currentTime, lessThan(pausedPosition + 10));
    expect(c.errorMessage, isNull);

    // ---- Waking from sleep, before the network is back
    final beforeSleep = c.currentTime;
    fake.offline = true;
    // A phone playing with its screen off isn't asleep, so there it has to be paused already.
    if (DevicePlatform.isAndroid && !DevicePlatform.isTV) {
      c.pause();
      await pumpUntil(tester, () => !c.isPlaying, 'pausing before sleep');
    }
    c.wokeFromSleep();
    await pumpUntil(tester, () => !c.isPlaying, 'pausing after sleep');
    c.play();
    await tester.pump(const Duration(seconds: 4));
    expect(c.errorMessage, isNull);
    expect(c.isRecovering, isTrue);
    expect(c.item?.ratingKey, '212');
    fake.offline = false;
    await pumpUntil(tester, () => c.isPlaying && !c.isRecovering && c.currentTime > beforeSleep + 0.3, 'playing on after sleep', timeout: 40);
    expect(c.currentTime, lessThan(beforeSleep + 10));

    // ---- Still watching?
    // Nobody has touched anything for a while…
    Activity.lastInput = DateTime.now().subtract(const Duration(minutes: 5));
    c.askStillWatchingNow(grace: 3);
    await pumpUntil(tester, () => find.text('Still watching?').evaluate().isNotEmpty, 'the Still Watching question');
    await shot(tester, '6-still-watching');
    await pumpUntil(tester, () => !c.isPlaying, 'pausing when nobody answers', timeout: 10);
    // It remembers where you dozed off and offers to go back there.
    await pumpUntil(tester, () => find.text('Sleep well').evaluate().isNotEmpty, 'the Sleep Well card');
    expect(c.lastDoze?.item.ratingKey, '212');
    await shot(tester, '7-sleep-well');
    c.play();
    await pumpUntil(tester, () => c.isPlaying, 'playing again');

    // ---- Up next
    c.seek(37);
    await pumpUntil(tester, () => c.upNextSecondsLeft != null, 'the Up Next countdown', timeout: 15);
    await settle(tester);
    await shot(tester, '8-up-next');
    expect(fake.scrobbled, contains('212'));
    await tester.tap(find.text('Play Now'));
    await pumpUntil(tester, () => c.item?.ratingKey == '213', 'episode 3', timeout: 30);
    // Seeking before the new video is open waits for it, and the old position isn't taken for the new one's.
    c.seek(5);
    await pumpUntil(tester, () {
      expect(c.currentTime, lessThan(30), reason: 'episode 2\'s position');
      return c.isPlaying && c.currentTime > 6;
    }, 'episode 3 playing from 0:05', timeout: 30);
    final reported = fake.timelines.where((t) => t['ratingKey'] == '213').map((t) => int.parse(t['time']!));
    expect(reported.every((ms) => ms < 30000), isTrue, reason: 'Plex was told $reported');

    // ---- Playing on with the screen off (Android phones)
    if (BackgroundPlayback.enabled) {
      var running = false;
      await pumpUntil(tester, () {
        DevicePlatform.playbackServiceRunning.then((r) => running = r);
        return running;
      }, 'the playback service');
      final background = BackgroundPlayback.current!;
      expect(background.keepsPlaying, isTrue);
      BackgroundPlayback.appStateChanged(c, background, AppLifecycleState.hidden);
      BackgroundPlayback.appStateChanged(c, background, AppLifecycleState.paused);
      expect(c.videoOutput, isFalse);
      final before = c.currentTime;
      await pumpUntil(tester, () => c.isPlaying && c.currentTime > before + 2, 'sound playing on in the background');
      // The lock screen's buttons.
      DevicePlatform.onMediaAction!('pause');
      await pumpUntil(tester, () => !c.isPlaying, 'pausing from the lock screen');
      DevicePlatform.onMediaAction!('play');
      await pumpUntil(tester, () => c.isPlaying, 'playing from the lock screen');
      // A shake gives the sleep timer 15 more minutes, and counts as being awake.
      c.sleepTimer.start(30);
      final left = c.sleepTimer.remaining;
      Activity.lastInput = DateTime.now().subtract(const Duration(minutes: 5));
      DevicePlatform.onMediaAction!('shake');
      expect(c.sleepTimer.remaining, closeTo(left + 15 * 60, 5));
      expect(Activity.idleSeconds, lessThan(5));
      BackgroundPlayback.appStateChanged(c, background, AppLifecycleState.resumed);
      expect(c.videoOutput, isTrue);
      await pumpUntil(tester, () => c.isPlaying && c.currentTime > 1, 'the picture back');
    }

    // ---- "When this video ends", by link
    await runner.run(Uri.parse('pillowcast://sleep?end'));
    expect(c.sleepTimer.mode, SleepMode.endOfItem);
    c.seek(37);
    await pumpUntil(tester, () => !c.isPlaying && c.sleepTimer.mode == SleepMode.off, 'stopping at the end', timeout: 15);
    await tester.pump(const Duration(seconds: 2));
    expect(c.item?.ratingKey, '213', reason: 'nothing more plays after the sleep timer ends');
    expect(c.upNextSecondsLeft, isNull);
    await shot(tester, '9-stopped-at-end');

    // ---- Back to the app
    await navigatorKey.currentState!.maybePop();
    await pumpUntil(tester, () => PlayerRegistry.current == null, 'closing the player', timeout: 10);
    if (BackgroundPlayback.available) {
      var running = true;
      await pumpUntil(tester, () {
        DevicePlatform.playbackServiceRunning.then((r) => running = r);
        return !running;
      }, 'the playback service stopping');
    }
    await settle(tester);
    expect(fake.scrobbled, contains('213'));
  });
}

/// Pumps frames until [done], failing after [timeout] seconds. The app animates constantly, so
/// pumpAndSettle would never return.
Future<void> pumpUntil(WidgetTester tester, bool Function() done, String what, {int timeout = 20}) async {
  final end = DateTime.now().add(Duration(seconds: timeout));
  while (!done()) {
    if (DateTime.now().isAfter(end)) {
      await shot(tester, 'failed-${what.replaceAll(RegExp(r'[^a-zA-Z0-9]+'), '-')}');
      final c = PlayerRegistry.current;
      final state = c == null
          ? 'no player'
          : 'item ${c.item?.ratingKey}, ${c.currentTime.toStringAsFixed(1)}/${c.duration.toStringAsFixed(1)} s, '
              'playing ${c.isPlaying}, buffering ${c.isBuffering}, completed ${c.player.state.completed}, '
              'sleep ${c.sleepTimer.mode}, up next ${c.upNextSecondsLeft}, error ${c.errorMessage}';
      debugPrint('Last requests:\n  ${fake.requests.reversed.take(12).toList().reversed.join('\n  ')}');
      debugPrint('mpv:\n  ${c?.recentLog.join('\n  ')}');
      fail('Timed out waiting for $what ($state)');
    }
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Saves a picture of the app. Desktop runs write build/screenshots/ directly; on Android they
/// travel back to `flutter drive` in the test's report data.
Future<void> shot(WidgetTester tester, String name) async {
  try {
    final boundary = _root.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) return;
    final scale = double.tryParse(Platform.environment['PILLOWCAST_SHOT_SCALE'] ?? '') ?? 1;
    final image = await boundary.toImage(pixelRatio: scale);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (bytes == null) return;
    final png = bytes.buffer.asUint8List();
    _shots[name] = base64Encode(png);
    IntegrationTestWidgetsFlutterBinding.instance.reportData = {'screenshots': _shots};
    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      final dir = Directory('build/screenshots')..createSync(recursive: true);
      File('${dir.path}/$name.png').writeAsBytesSync(png);
    }
  } catch (e) {
    debugPrint('Screenshot $name failed: $e');
  }
}
