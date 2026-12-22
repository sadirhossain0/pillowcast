import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/bedtime.dart';
import '../core/links.dart';
import '../core/plex_models.dart';
import '../core/prefs.dart';
import '../state/app_model.dart';
import 'detail.dart';
import 'nav.dart';
import 'theme.dart';
import 'widgets.dart';

/// Continue Watching from every server, then each server's own rows.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<PlexItem> continueWatching = [];
  List<PlexHub> hubs = [];
  bool loading = true;
  int _seen = -1;
  String _serversSeen = '';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = context.watch<AppModel>();
    final servers = app.connectedServers.map((s) => s.machineID).join(',');
    if (app.refreshID != _seen || servers != _serversSeen) {
      _seen = app.refreshID;
      _serversSeen = servers;
      _load(app);
    }
  }

  Future<void> _load(AppModel app) async {
    final all = <PlexHub>[];
    await Future.wait([
      for (final s in app.connectedServers) s.homeHubs().then(all.addAll).catchError((_) {}),
    ]);
    final cw = <PlexItem>[];
    final seen = <String>{};
    for (final h in all.where((h) => h.isContinueWatching)) {
      for (final i in h.items) {
        if (seen.add(i.id)) cw.add(i);
      }
    }
    cw.sort((a, b) => (b.lastViewedAt ?? 0).compareTo(a.lastViewedAt ?? 0));
    final rest = all.where((h) => !h.isContinueWatching && h.items.isNotEmpty).toList();
    final order = app.connectedServers.map((s) => s.machineID).toList();
    rest.sort((a, b) => order.indexOf(a.serverID).compareTo(order.indexOf(b.serverID)));
    if (!mounted) return;
    setState(() {
      continueWatching = cw;
      hubs = rest;
      loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppModel>();
    if (loading) return const StatusMessage(text: 'Loading your shows…', loading: true);
    final feature = continueWatching.firstOrNull ?? hubs.expand((h) => h.items).where((i) => i.art != null).firstOrNull;
    return RefreshIndicator(
      onRefresh: () async => app.refresh(),
      child: ListView(
        padding: const EdgeInsets.only(bottom: 48),
        children: [
          if (feature != null) _Banner(item: feature),
          if (app.offlineServers.isNotEmpty && app.connectedServers.isNotEmpty)
            Padding(
              padding: EdgeInsets.fromLTRB(pagePadding(context), 20, pagePadding(context), 0),
              child: _OfflineNotice(servers: app.offlineServers),
            ),
          ListenableBuilder(
            listenable: SleepJournal.shared,
            builder: (context, _) {
              final record = SleepJournal.shared.bannerRecord;
              if (record == null) return const SizedBox.shrink();
              final pad = pagePadding(context);
              return Padding(padding: EdgeInsets.fromLTRB(pad, 20, pad, 0), child: DozeCard(record: record));
            },
          ),
          ListenableBuilder(
            listenable: Listenable.merge([SleepMix.shared, Prefs.instance, SleepStats.shared]),
            builder: (context, _) {
              final plan = GoToSleep.plan(
                continueWatching: continueWatching,
                mixCount: SleepMix.shared.shows.length,
                minutes: Prefs.instance.getInt(Prefs.goToSleepMinutes),
                dims: Prefs.instance.getBool(Prefs.goToSleepDims),
              );
              if (plan == null) return const SizedBox.shrink();
              final pad = pagePadding(context);
              return Padding(padding: EdgeInsets.fromLTRB(pad, 20, pad, 0), child: _GoToSleepCard(plan: plan));
            },
          ),
          if (continueWatching.isNotEmpty)
            Shelf(title: 'Continue Watching', children: [
              for (final (i, item) in continueWatching.indexed)
                LandscapeCard(
                  item: item,
                  autofocus: i == 0 && feature == null,
                  onTap: () => playItem(context, item),
                ),
            ]),
          for (final hub in hubs)
            Shelf(
              title: app.hasSeveralServers ? '${hub.title}  ·  ${hub.serverName}' : hub.title,
              children: [
                for (final item in hub.items)
                  item.type == 'episode' || item.type == 'clip'
                      ? LandscapeCard(item: item, onTap: () => openItem(context, item))
                      : PosterCard(item: item, onTap: () => openItem(context, item)),
              ],
            ),
          if (continueWatching.isEmpty && hubs.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 80),
              child: StatusMessage(text: 'Nothing here yet. Add some movies or shows to your Plex server.', icon: Icons.movie_filter_outlined),
            ),
        ],
      ),
    );
  }
}

/// "Living Room is offline, so its shows aren't here." With a way to try again.
class _OfflineNotice extends StatelessWidget {
  const _OfflineNotice({required this.servers});
  final List<ServerState> servers;

  static String headline(List<String> names) {
    final list = names.length <= 2 ? names.join(' and ') : '${names.length} of your servers';
    return names.length == 1 ? '$list is offline, so its shows aren\'t here.' : '$list are offline, so their shows aren\'t here.';
  }

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppModel>();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AppTheme.offline.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.offline.withValues(alpha: 0.25)),
      ),
      child: Row(children: [
        const Icon(Icons.wifi_off_rounded, color: AppTheme.offline),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(headline([for (final s in servers) s.name]), style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            const Text('Check that the server\'s computer is awake and Plex Media Server is running.',
                style: TextStyle(color: AppTheme.subtle, fontSize: 12)),
          ]),
        ),
        const SizedBox(width: 8),
        TextButton.icon(
          icon: const Icon(Icons.refresh),
          label: const Text('Try Again'),
          onPressed: () async {
            for (final s in servers) {
              await app.reconnect(s.id);
            }
          },
        ),
      ]),
    );
  }
}

/// Start bedtime in one tap.
class _GoToSleepCard extends StatelessWidget {
  const _GoToSleepCard({required this.plan});
  final GoToSleep plan;

  @override
  Widget build(BuildContext context) {
    final button = PrimaryButton(
      icon: Icons.bedtime_rounded,
      label: 'Go to Sleep',
      onPressed: () => unawaited(play(context, plan.request)),
    );
    final stats = SleepStats.shared, sentence = stats.sentence, suggested = stats.suggestedTimer;
    final text = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('Ready for bed?', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
      const SizedBox(height: 2),
      Text(plan.summary, style: const TextStyle(color: AppTheme.subtle)),
      if (sentence != null) ...[
        const SizedBox(height: 6),
        Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
          Text(
            suggested != null && suggested != plan.minutes ? '$sentence A $suggested-minute timer would cover most nights.' : sentence,
            style: const TextStyle(color: AppTheme.subtle, fontSize: 13),
          ),
          if (suggested != null && suggested != plan.minutes)
            TextButton(
              onPressed: () => Prefs.instance.setInt(Prefs.goToSleepMinutes, suggested),
              child: Text('Use $suggested minutes'),
            ),
        ]),
      ],
    ]);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(color: AppTheme.card, borderRadius: BorderRadius.circular(16)),
      child: LayoutBuilder(
        builder: (context, box) => box.maxWidth < 460
            ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [text, const SizedBox(height: 12), button])
            : Row(children: [
                const Icon(Icons.bed_rounded, color: AppTheme.accent, size: 28),
                const SizedBox(width: 14),
                Expanded(child: text),
                const SizedBox(width: 12),
                button,
              ]),
      ),
    );
  }
}

/// A large backdrop for what you were last watching, with Play and More Info.
class _Banner extends StatefulWidget {
  const _Banner({required this.item});
  final PlexItem item;
  @override
  State<_Banner> createState() => _BannerState();
}

class _BannerState extends State<_Banner> with SingleTickerProviderStateMixin {
  late final _drift = AnimationController(vsync: this, duration: const Duration(seconds: 24))..repeat(reverse: true);

  @override
  void dispose() {
    _drift.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final s = context.read<AppModel>().serverFor(item);
    final size = MediaQuery.sizeOf(context);
    final height = (size.height * 0.52).clamp(260.0, 520.0);
    final pad = pagePadding(context);
    final isResume = item.progress != null;
    return SizedBox(
      height: height,
      child: Stack(fit: StackFit.expand, children: [
        AnimatedBuilder(
          animation: _drift,
          builder: (_, child) => Transform.scale(scale: 1.04 + 0.04 * _drift.value, child: child),
          child: NetImage(s?.imageURL(item.backdropPath ?? item.landscapePath, 1920, 1080), cacheWidth: 1920),
        ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x330E0D17), Color(0x000E0D17), Color(0xEE0E0D17), AppTheme.background],
              stops: [0, 0.35, 0.85, 1],
            ),
          ),
        ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(colors: [Color(0xCC0E0D17), Color(0x000E0D17)], stops: [0, 0.6]),
          ),
        ),
        Positioned(
          left: pad,
          right: pad,
          bottom: 20,
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: AppTheme.slow,
            curve: AppTheme.spring,
            builder: (_, t, child) => Opacity(opacity: t, child: Transform.translate(offset: Offset(0, 16 * (1 - t)), child: child)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(isResume ? 'CONTINUE WATCHING' : 'NEW ON PLEX',
                  style: const TextStyle(color: AppTheme.accent, fontWeight: FontWeight.w700, letterSpacing: 1.6, fontSize: 12)),
              const SizedBox(height: 6),
              Text(item.cardTitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w800)),
              if (item.type == 'episode')
                Text(item.cardSubtitle, style: const TextStyle(color: AppTheme.subtle, fontSize: 16)),
              if (item.progress != null) ...[
                const SizedBox(height: 10),
                SizedBox(width: 220, child: ClipRRect(borderRadius: BorderRadius.circular(2), child: ProgressLine(item.progress!))),
                const SizedBox(height: 4),
                Text(item.remainingText ?? '', style: const TextStyle(color: AppTheme.subtle, fontSize: 12)),
              ],
              const SizedBox(height: 16),
              Wrap(spacing: 12, runSpacing: 12, children: [
                PrimaryButton(
                  autofocus: true,
                  icon: Icons.play_arrow_rounded,
                  label: isResume ? 'Resume' : 'Play',
                  onPressed: () => unawaited(playItem(context, item)),
                ),
                SecondaryButton(icon: Icons.info_outline, label: 'More Info', onPressed: () => openItem(context, item)),
              ]),
            ]),
          ),
        ),
      ]),
    );
  }
}
