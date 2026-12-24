import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/bedtime.dart';
import '../core/links.dart';
import '../core/platform.dart';
import '../core/plex_api.dart';
import '../core/plex_models.dart';
import '../core/prefs.dart';
import '../core/sleep_timer.dart';
import '../core/updater.dart';
import '../player/window_modes.dart';
import '../state/app_model.dart';
import 'manage.dart';
import 'nav.dart';
import 'theme.dart';
import 'widgets.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final prefs = context.watch<Prefs>();
    final app = context.watch<AppModel>();
    final updater = context.watch<Updater>();
    final pad = pagePadding(context);

    Widget section(String title, List<Widget> children) => Padding(
          padding: const EdgeInsets.only(top: 24),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title.toUpperCase(), style: TextStyle(color: AppTheme.accent, fontWeight: FontWeight.w700, letterSpacing: 1.2, fontSize: 12)),
            const SizedBox(height: 6),
            Container(
              decoration: BoxDecoration(color: AppTheme.card, borderRadius: BorderRadius.circular(14)),
              child: Column(children: children),
            ),
          ]),
        );

    Widget toggle(String title, String key, {String? subtitle}) => SwitchListTile(
          title: Text(title),
          subtitle: subtitle == null ? null : Text(subtitle, style: const TextStyle(color: AppTheme.subtle)),
          value: prefs.getBool(key),
          onChanged: (v) => prefs.setBool(key, v),
        );

    Widget choice<T>(String title, T value, List<(T, String)> options, void Function(T) onChanged) => ListTile(
          title: Text(title),
          trailing: DropdownButton<T>(
            value: value,
            underline: const SizedBox.shrink(),
            items: [for (final (v, t) in options) DropdownMenuItem(value: v, child: Text(t))],
            onChanged: (v) {
              if (v != null) onChanged(v);
            },
          ),
        );

    return ListView(
      padding: EdgeInsets.fromLTRB(pad, 24, pad, 48),
      children: [
        Text('Settings', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
        section('Look', [
          choice('Look', Look.named(prefs.getString(Prefs.look)), [for (final l in Look.values) (l, l.title)],
              (l) => prefs.setString(Prefs.look, l.name)),
        ]),
        section('Account', [
          ListTile(
            leading: const Icon(Icons.account_circle_outlined),
            title: Text(app.user?.displayName ?? 'Plex account'),
            subtitle: Text(
              [
                if (app.activeProfile != null) 'Profile: ${app.activeProfile!.title}',
                '${app.connectedServers.length} of ${app.servers.length} server${app.servers.length == 1 ? '' : 's'} connected',
              ].join('  ·  '),
              style: const TextStyle(color: AppTheme.subtle),
            ),
          ),
          if (app.profiles.length > 1)
            ListTile(
              leading: const Icon(Icons.people_outline),
              title: const Text('Switch Profile'),
              onTap: () => showProfiles(context),
            ),
          for (final s in app.servers)
            ListTile(
              leading: ServerDot(state: s),
              title: Text(s.name),
              subtitle: Text(s.isOnline ? (s.connection!.isLocal ? 'On your network' : 'Remote') : (s.error ?? 'Connecting…'),
                  maxLines: 2, style: const TextStyle(color: AppTheme.subtle)),
              trailing: s.isOnline || s.isConnecting ? null : TextButton(onPressed: () => app.reconnect(s.id), child: const Text('Retry')),
            ),
          for (final s in app.connectedServers)
            if (s.owned)
              ListTile(
                leading: const Icon(Icons.dns_outlined),
                title: Text(app.hasSeveralServers ? 'Server Settings: ${s.name}' : 'Server Settings'),
                subtitle: const Text('Everything the Plex server can be set to do, and what\'s playing on it',
                    style: TextStyle(color: AppTheme.subtle)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(fadeRoute(ServerSettingsScreen(server: s))),
              ),
          ListTile(
            leading: const Icon(Icons.logout),
            title: const Text('Sign Out'),
            onTap: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (c) => AlertDialog(
                  title: const Text('Sign out of Plex?'),
                  content: const Text('You can sign in again at any time.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                    FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Sign Out')),
                  ],
                ),
              );
              if (ok == true) await app.signOut();
            },
          ),
        ]),
        section('Playback', [
          choice('Streaming quality', StreamQuality.current, [for (final q in StreamQuality.values) (q, q.title)],
              (q) => prefs.setString(Prefs.quality, q.name)),
          toggle('Play the next episode automatically', Prefs.autoplay),
          toggle('Skip intros automatically', Prefs.autoSkipIntro,
              subtitle: 'When your server has detected them (a Plex Pass feature).'),
          toggle('Skip credits automatically', Prefs.autoSkipCredits,
              subtitle: 'Credits music is often loud. Goes on to the next episode only when autoplay or a sleep timer would.'),
          if (DevicePlatform.isAndroid && !DevicePlatform.isTV)
            toggle('Keep playing with the screen off', Prefs.backgroundPlayback,
                subtitle: 'The sound carries on when you lock the phone or switch apps, with controls on the lock screen. '
                    'It stops when the sleep timer ends.'),
          if (DevicePlatform.isAndroid && !DevicePlatform.isTV)
            toggle('Picture in picture when leaving the app', Prefs.autoPiP, subtitle: 'Keeps the video playing in a small window.'),
          toggle('Use the graphics card for video', Prefs.hardwareVideo,
              subtitle: 'Turn this off if videos stay black or never start. Applies to the next video.'),
          choice('Subtitle size', prefs.getInt(Prefs.subtitleSize), [
            for (final (size, title) in const [(75, 'Small'), (100, 'Medium'), (125, 'Large'), (150, 'Larger'), (200, 'Huge')])
              (size, title),
          ], (v) => prefs.setInt(Prefs.subtitleSize, v)),
          choice('Behind subtitles', prefs.getString(Prefs.subtitleBackground), const [
            ('shadow', 'A soft shadow'),
            ('box', 'A dark box'),
            ('none', 'Nothing'),
          ], (v) => prefs.setString(Prefs.subtitleBackground, v)),
        ]),
        section('Go to Sleep', [
          choice('Sleep timer', prefs.getInt(Prefs.goToSleepMinutes),
              [for (final m in GoToSleep.timerChoices) (m, m == 0 ? 'None' : '$m minutes')], (m) => prefs.setInt(Prefs.goToSleepMinutes, m)),
          toggle('Start with the screen dimmed', Prefs.goToSleepDims,
              subtitle: 'The Go to Sleep button on Home plays your Sleep Mix, or what you were last watching if the mix is empty.'),
          ListenableBuilder(
            listenable: SleepStats.shared,
            builder: (context, _) {
              final stats = SleepStats.shared;
              final n = stats.nights.length;
              return ListTile(
                leading: const Icon(Icons.insights_rounded),
                title: Text(stats.sentence ?? 'Learning how long you take to fall asleep'),
                subtitle: Text(
                  n < SleepStats.enough
                      ? 'After ${SleepStats.enough} nights that end with the sleep timer, Home suggests a timer length. $n so far. Kept on this device only.'
                      : 'From your last ${n > 30 ? 30 : n} nights that ended with the sleep timer. Kept on this device only.',
                  style: const TextStyle(color: AppTheme.subtle),
                ),
                trailing: n == 0 ? null : TextButton(onPressed: stats.clear, child: const Text('Forget')),
              );
            },
          ),
        ]),
        section('Bedtime', [
          toggle('Fade the sound out before the sleep timer ends', Prefs.sleepFade),
          choice('Fade over the last', prefs.getInt(Prefs.sleepFadeMinutes),
              [for (final m in SleepTimer.fadeChoices) (m, m == 1 ? '1 minute' : '$m minutes')],
              (m) => prefs.setInt(Prefs.sleepFadeMinutes, m)),
          toggle('Turn subtitles off when a sleep timer starts', Prefs.hideSubtitlesWhenSleeping),
          choice('When the sleep timer ends', SleepEndAction.current, [
            for (final a in SleepEndAction.values)
              if (a == SleepEndAction.pause || DevicePlatform.isDesktop) (a, a.title),
          ], (a) => prefs.setString(Prefs.sleepAction, a.name)),
          choice('Ask “Still watching?”', StillWatching.minutes, [for (final m in StillWatching.choices) (m, StillWatching.title(m))],
              (m) => prefs.setInt(Prefs.stillWatching, m)),
          if (DevicePlatform.isAndroid && !DevicePlatform.isTV)
            toggle('Shake for ${SleepTimer.snoozeMinutes} more minutes', Prefs.shakeToSnooze,
                subtitle: 'While a sleep timer counts down, give the phone a good shake. It buzzes to confirm.'),
          toggle('Bedtime look', Prefs.bedtimeLook, subtitle: 'The picture slowly dims and warms as the sleep timer runs out.'),
          choice('Episodes that play while you sleep', SleptThroughMode.current,
              [for (final m in SleptThroughMode.values) (m, m.title)], (m) => prefs.setString(Prefs.sleptThrough, m.name)),
        ]),
        if (DevicePlatform.isDesktop)
          section('Windows', [
            toggle('Keep the player on top of other windows', Prefs.keepOnTop),
            choice('Mini player see-through', prefs.getDouble(Prefs.miniOpacity),
                [for (final o in WindowModes.miniOpacities) (o, o == 1 ? 'Solid' : '${((1 - o) * 100).round()}% see-through')],
                (o) => prefs.setDouble(Prefs.miniOpacity, o)),
          ]),
        if (updater.supported)
          section('Updates', [
            toggle('Update automatically', Prefs.autoUpdate,
                subtitle: DevicePlatform.isWindows
                    ? 'Downloads new versions in the background and installs them when Pillowcast restarts.'
                    : 'Downloads new versions in the background. Android asks before installing them.'),
            ListTile(
              title: Text('Version ${PlexIdentity.version}'),
              subtitle: Text(_updateStatus(updater), style: const TextStyle(color: AppTheme.subtle)),
              trailing: updater.phase == UpdatePhase.ready
                  ? FilledButton(
                      onPressed: updater.install,
                      child: Text(DevicePlatform.isWindows ? 'Restart to Update' : 'Install'),
                    )
                  : OutlinedButton(onPressed: updater.busy ? null : updater.check, child: const Text('Check Now')),
            ),
          ]),
        section('Links', [
          const ListTile(
            leading: Icon(Icons.link),
            title: Text('pillowcast:// links'),
            subtitle: Text(
              'Start Pillowcast from shortcuts, scripts or another app:\n'
              'pillowcast://play?show=Friends&sleep=45\n'
              'pillowcast://sleep?minutes=30   ·   pillowcast://mix   ·   pillowcast://pause',
              style: TextStyle(color: AppTheme.subtle, height: 1.5),
            ),
          ),
        ]),
        const SizedBox(height: 24),
        Text('Pillowcast ${PlexIdentity.version}. Not made by or connected with Plex, Inc.',
            style: const TextStyle(color: AppTheme.faint, fontSize: 12)),
      ],
    );
  }
}

String _updateStatus(Updater u) => switch (u.phase) {
      UpdatePhase.idle => 'Not checked yet',
      UpdatePhase.checking => 'Checking…',
      UpdatePhase.downloading => 'Downloading…',
      UpdatePhase.ready => u.message ?? 'Version ${u.readyVersion} is ready',
      UpdatePhase.upToDate => 'Up to date',
      UpdatePhase.failed => u.message ?? "Couldn't check for updates",
    };

/// Plex Home: who's watching, with PINs for protected profiles.
Future<void> showProfiles(BuildContext context) async {
  final app = context.read<AppModel>();
  await showDialog(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Who\'s watching?'),
      content: Wrap(spacing: 20, runSpacing: 20, children: [
        for (final p in app.profiles)
          SizedBox(
            width: 100,
            child: Column(children: [
              FocusCard(
                radius: 44,
                autofocus: p.uuid == app.activeProfile?.uuid,
                onTap: () async {
                  Navigator.pop(c);
                  await _switchTo(context, p);
                },
                child: Container(
                  width: 84,
                  height: 84,
                  decoration: BoxDecoration(
                    gradient: p.uuid == app.activeProfile?.uuid ? AppTheme.accentGradient : null,
                    color: AppTheme.card,
                  ),
                  padding: const EdgeInsets.all(3),
                  child: ClipOval(
                    child: NetImage(p.thumb,
                        placeholder: Container(
                          color: AppTheme.surface,
                          alignment: Alignment.center,
                          child: Text(p.title.isEmpty ? '?' : p.title[0], style: const TextStyle(fontSize: 30)),
                        )),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                if (p.isProtected) const Padding(padding: EdgeInsets.only(right: 4), child: Icon(Icons.lock, size: 13, color: AppTheme.subtle)),
                Flexible(child: Text(p.title, overflow: TextOverflow.ellipsis)),
              ]),
            ]),
          ),
      ]),
    ),
  );
}

Future<void> _switchTo(BuildContext context, PlexHomeUser profile) async {
  final app = context.read<AppModel>();
  String? pin;
  if (profile.isProtected) {
    final field = TextEditingController();
    pin = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('PIN for ${profile.title}'),
        content: TextField(
          controller: field,
          autofocus: true,
          obscureText: true,
          keyboardType: TextInputType.number,
          maxLength: 4,
          onSubmitted: (v) => Navigator.pop(c, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, field.text), child: const Text('Switch')),
        ],
      ),
    );
    if (pin == null) return;
  }
  try {
    await app.switchProfile(profile, pin);
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
  }
}

/// Shown once after signing in: the few bedtime choices that matter most. All of them are in Settings too.
Future<void> showBedtimeSetup(BuildContext context) => showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Set up bedtime'),
        content: SizedBox(
          width: 480,
          child: ListenableBuilder(
            listenable: Prefs.instance,
            builder: (context, _) {
              final prefs = Prefs.instance;
              Widget choice<T>(String title, T value, List<(T, String)> options, void Function(T) onChanged) => ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(title),
                    trailing: DropdownButton<T>(
                      value: value,
                      underline: const SizedBox.shrink(),
                      items: [for (final (v, t) in options) DropdownMenuItem(value: v, child: Text(t))],
                      onChanged: (v) {
                        if (v != null) onChanged(v);
                      },
                    ),
                  );
              Widget toggle(String title, String key) => SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(title),
                    value: prefs.getBool(key),
                    onChanged: (v) => prefs.setBool(key, v),
                  );
              return SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('You can change these any time in Settings.', style: TextStyle(color: AppTheme.subtle)),
                  const SizedBox(height: 8),
                  choice('Go to Sleep starts a sleep timer of', prefs.getInt(Prefs.goToSleepMinutes),
                      [for (final m in GoToSleep.timerChoices) (m, m == 0 ? 'None' : '$m minutes')], (m) => prefs.setInt(Prefs.goToSleepMinutes, m)),
                  toggle('Start Go to Sleep with the screen dimmed', Prefs.goToSleepDims),
                  toggle('Fade the sound out as the timer runs out', Prefs.sleepFade),
                  if (prefs.getBool(Prefs.sleepFade))
                    choice('Fade over the last', prefs.getInt(Prefs.sleepFadeMinutes),
                        [for (final m in SleepTimer.fadeChoices) (m, m == 1 ? '1 minute' : '$m minutes')], (m) => prefs.setInt(Prefs.sleepFadeMinutes, m)),
                  toggle('Turn subtitles off when a sleep timer starts', Prefs.hideSubtitlesWhenSleeping),
                  const SizedBox(height: 8),
                  const Text('Tip: add comfort shows to your Sleep Mix, and Go to Sleep plays them at random.',
                      style: TextStyle(color: AppTheme.subtle, fontSize: 12)),
                ]),
              );
            },
          ),
        ),
        actions: [FilledButton(autofocus: true, onPressed: () => Navigator.pop(c), child: const Text('Done'))],
      ),
    );
