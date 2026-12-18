import '../core/bedtime.dart';
import '../core/links.dart';
import '../player/player_controller.dart';
import '../ui/nav.dart';
import 'app_model.dart';

/// Carries out a pillowcast:// link.
class LinkRunner {
  LinkRunner(this.app);
  final AppModel app;

  Future<void> run(Uri url) async {
    final link = ShortcutLink.parse(url);
    if (link == null) {
      app.notice('Pillowcast doesn\'t understand the link “$url”.');
      return;
    }
    final player = PlayerRegistry.current;
    switch (link) {
      case LinkSleep(:final command):
        if (player != null) {
          command.apply(player.sleepTimer);
          player.flash(command.confirmation);
        } else {
          PlayerRegistry.setPendingSleep(command);
        }
      case LinkPause():
        player?.pause();
      case LinkResume():
        player?.play();
      case LinkToggle():
        player?.togglePlayPause();
      case LinkMix(:final minutes):
        if (SleepMix.shared.shows.isEmpty) {
          app.notice('Your Sleep Mix is empty. Pick a few comfort shows under Sleep Mix first.');
          return;
        }
        if (!await app.waitUntilReady()) return _notReady();
        await playFromAnywhere(PlayRequest.mix(minutes ?? SleepMix.shared.minutes));
      case LinkPlay(:final query, :final showsOnly, :final isPrivate, :final sleep):
        if (!await app.waitUntilReady()) return _notReady();
        final item = await app.findForShortcut(query, showsOnly: showsOnly);
        if (item == null) {
          app.notice('Couldn\'t find “$query” on your Plex servers.');
          return;
        }
        await playFromAnywhere(PlayRequest(
          ratingKey: item.ratingKey,
          serverID: item.serverID,
          isPrivate: isPrivate,
          sleepMinutes: sleep is SleepMinutes ? sleep.minutes : null,
          sleepAfterEpisodes: sleep is SleepAfterEpisodes ? sleep.more : null,
        ));
    }
  }

  void _notReady() => app.notice('Pillowcast isn\'t connected to Plex yet. Sign in, then try the link again.');
}
