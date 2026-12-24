import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/bedtime.dart';
import '../core/links.dart';
import '../core/platform.dart';
import '../core/plex_models.dart';
import '../core/prefs.dart';
import '../state/app_model.dart';
import 'detail.dart';
import 'nav.dart';
import 'theme.dart';
import 'widgets.dart';

/// Continue Watching from every server, then each server's own rows.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.onSearch});
  final VoidCallback onSearch;
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<PlexItem> continueWatching = [];
  List<PlexHub> hubs = [];
  /// What you've played most, for the Top 10 look.
  List<PlexItem> topTen = [];
  bool loading = true;
  Look? _lookSeen;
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
      _lookSeen = null;
    }
  }

  Future<void> _loadTopTen(AppModel app) async {
    final all = <PlexItem>[];
    await Future.wait([
      for (final state in app.servers)
        for (final lib in state.libraries)
          if (state.connection != null && (lib.type == 'movie' || lib.type == 'show'))
            state.connection!.mostPlayed(lib.key).then(all.addAll).catchError((_) {}),
    ]);
    all.sort((a, b) => (b.viewCount ?? 0).compareTo(a.viewCount ?? 0));
    if (mounted) setState(() => topTen = all.take(10).toList());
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
    final look = AppTheme.look;
    if (_lookSeen != look) {
      _lookSeen = look;
      if (look == Look.topTen) unawaited(_loadTopTen(app));
    }
    final wide = DevicePlatform.isTV || MediaQuery.sizeOf(context).width >= 900;
    // The Sidebar look starts with what you were watching; the others with a big picture.
    final feature = look == Look.sidebar
        ? null
        : continueWatching.firstOrNull ?? hubs.expand((h) => h.items).where((i) => i.art != null).firstOrNull;
    final pad = pagePadding(context);

    final notices = [
      if (app.offlineServers.isNotEmpty && app.connectedServers.isNotEmpty)
        Padding(
          padding: EdgeInsets.fromLTRB(pad, 20, pad, 0),
          child: _OfflineNotice(servers: app.offlineServers),
        ),
      ListenableBuilder(
        listenable: SleepJournal.shared,
        builder: (context, _) {
          final record = SleepJournal.shared.bannerRecord;
          if (record == null) return const SizedBox.shrink();
          return Padding(padding: EdgeInsets.fromLTRB(pad, 20, pad, 0), child: DozeCard(record: record));
        },
      ),
    ];
    final goToSleep = ListenableBuilder(
      listenable: Listenable.merge([SleepMix.shared, Prefs.instance, SleepStats.shared]),
      builder: (context, _) {
        final plan = GoToSleep.plan(
          continueWatching: continueWatching,
          mixCount: SleepMix.shared.shows.length,
          minutes: Prefs.instance.getInt(Prefs.goToSleepMinutes),
          dims: Prefs.instance.getBool(Prefs.goToSleepDims),
        );
        if (plan == null) return const SizedBox.shrink();
        return Padding(padding: EdgeInsets.fromLTRB(pad, 24, pad, 0), child: _GoToSleepCard(plan: plan));
      },
    );
    final continueShelf = [
      if (continueWatching.isNotEmpty)
        Shelf(title: 'Continue Watching', children: [
          for (final (i, item) in continueWatching.indexed)
            LandscapeCard(
              item: item,
              autofocus: i == 0 && feature == null,
              onTap: () => playItem(context, item),
              onLongPress: () => openItem(context, item),
            ),
        ]),
    ];

    // Ember shows what's new as a wall of posters instead of rows.
    final wall = <PlexItem>[];
    final rows = <PlexHub>[];
    final seen = <String>{};
    for (final hub in hubs) {
      if (look == Look.ember && hub.identifier.toLowerCase().contains('recent')) {
        wall.addAll(hub.items.where((i) => seen.add(i.id)));
      } else {
        rows.add(hub);
      }
    }

    return RefreshIndicator(
      onRefresh: () async => app.refresh(),
      child: ListView(
        padding: const EdgeInsets.only(bottom: 48),
        children: [
          if (look == Look.sidebar && wide) _SearchBox(onTap: widget.onSearch),
          if (feature != null) look == Look.ember ? _SplitBanner(item: feature) : _Banner(item: feature),
          ...notices,
          if (look == Look.sidebar) ...[...continueShelf, goToSleep],
          if (look == Look.topTen) ...[
            goToSleep,
            if (topTen.length >= 3)
              Shelf(title: 'Your Top ${topTen.length}', children: [
                for (final (i, item) in topTen.indexed) _RankedPoster(rank: i + 1, item: item),
              ]),
            ...continueShelf,
          ],
          if (look == Look.ember) ...[
            goToSleep,
            ...continueShelf,
            if (wall.isNotEmpty) _PosterWall(items: wall),
          ],
          for (final hub in rows)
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

/// Looks like a search field; opens Search.
class _SearchBox extends StatelessWidget {
  const _SearchBox({required this.onTap});
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(pagePadding(context), 22, pagePadding(context), 0),
        child: Material(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: onTap,
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              child: Row(children: [
                Icon(Icons.search_rounded, size: 21, color: AppTheme.subtle),
                SizedBox(width: 12),
                Text('Search your library', style: TextStyle(color: AppTheme.subtle, fontSize: 15)),
              ]),
            ),
          ),
        ),
      );
}

/// A poster with its place beside it, partly behind.
class _RankedPoster extends StatelessWidget {
  const _RankedPoster({required this.rank, required this.item});
  final int rank;
  final PlexItem item;
  @override
  Widget build(BuildContext context) {
    final two = rank >= 10;
    return SizedBox(
      width: two ? 268 : 212,
      height: 252,
      child: Stack(clipBehavior: Clip.none, children: [
        Positioned(
          left: 0,
          top: 8,
          child: Text('$rank',
              semanticsLabel: 'Number $rank',
              style: TextStyle(
                fontFamily: 'BebasNeue',
                fontSize: 220,
                height: 1,
                letterSpacing: two ? -10 : 0,
                foreground: Paint()
                  ..style = PaintingStyle.stroke
                  ..strokeWidth = 3
                  ..color = const Color(0xFF8D8F99),
              )),
        ),
        Positioned(right: 0, top: 0, child: PosterCard(item: item, width: 134, onTap: () => openItem(context, item))),
      ]),
    );
  }
}

class _PosterWall extends StatelessWidget {
  const _PosterWall({required this.items});
  final List<PlexItem> items;
  @override
  Widget build(BuildContext context) {
    final pad = pagePadding(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(pad, 26, pad, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Recently Added', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 12),
        LayoutBuilder(builder: (context, box) {
          final columns = max(3, (box.maxWidth / 168).floor());
          final width = (box.maxWidth - 16 * (columns - 1)) / columns;
          return Wrap(spacing: 16, runSpacing: 18, children: [
            for (final item in items.take(columns * 4)) PosterCard(item: item, width: width.floorToDouble(), onTap: () => openItem(context, item)),
          ]);
        }),
      ]),
    );
  }
}

/// Ember's first card: words on one side, the picture on the other.
class _SplitBanner extends StatelessWidget {
  const _SplitBanner({required this.item});
  final PlexItem item;
  @override
  Widget build(BuildContext context) {
    final s = context.read<AppModel>().serverFor(item);
    final pad = pagePadding(context);
    final picture = NetImage(s?.imageURL(item.backdropPath ?? item.landscapePath, 1280, 720), cacheWidth: 1280);
    return Padding(
      padding: EdgeInsets.fromLTRB(pad, 14, pad, 0),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(26),
        child: ColoredBox(
          color: AppTheme.surface,
          child: LayoutBuilder(builder: (context, box) {
            if (box.maxWidth < 640) {
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(height: 180, width: double.infinity, child: picture),
                Padding(padding: const EdgeInsets.all(20), child: _BannerDetails(item: item, small: true)),
              ]);
            }
            return IntrinsicHeight(
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Expanded(
                  flex: 2,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 270),
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Align(alignment: Alignment.centerLeft, child: _BannerDetails(item: item, small: box.maxWidth < 900)),
                    ),
                  ),
                ),
                Expanded(flex: 3, child: Stack(fit: StackFit.expand, children: [picture])),
              ]),
            );
          }),
        ),
      ),
    );
  }
}

/// The featured title, where you are in it, and its buttons.
class _BannerDetails extends StatelessWidget {
  const _BannerDetails({required this.item, required this.small});
  final PlexItem item;
  final bool small;
  @override
  Widget build(BuildContext context) {
    final isResume = item.progress != null;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(item.cardTitle, maxLines: 2, overflow: TextOverflow.ellipsis, style: AppTheme.heroTitle(small)),
      if (item.type == 'episode') ...[
        const SizedBox(height: 6),
        Text(item.cardSubtitle, style: const TextStyle(color: Color(0xCCFFFFFF), fontSize: 16)),
      ],
      if (isResume) ...[
        const SizedBox(height: 12),
        SizedBox(width: 220, child: ClipRRect(borderRadius: BorderRadius.circular(2), child: ProgressLine(item.progress!))),
        const SizedBox(height: 5),
        Text(item.remainingText ?? '', style: const TextStyle(color: Color(0xCCFFFFFF), fontSize: 13)),
      ],
      const SizedBox(height: 18),
      Wrap(spacing: 12, runSpacing: 12, children: [
        PrimaryButton(
          autofocus: true,
          icon: Icons.play_arrow_rounded,
          label: isResume ? 'Resume' : 'Play',
          onPressed: () => unawaited(playItem(context, item)),
        ),
        SecondaryButton(icon: Icons.info_outline, label: 'More Info', onPressed: () => openItem(context, item)),
      ]),
    ]);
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
                Icon(Icons.bed_rounded, color: AppTheme.accent, size: 28),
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
    final height = (size.height * 0.6).clamp(330.0, 600.0);
    final pad = pagePadding(context);
    return SizedBox(
      height: height,
      child: Stack(fit: StackFit.expand, children: [
        ClipRect(
          child: AnimatedBuilder(
            animation: _drift,
            builder: (_, child) => Transform.scale(scale: 1.04 + 0.04 * _drift.value, child: child),
            child: NetImage(s?.imageURL(item.backdropPath ?? item.landscapePath, 1920, 1080), cacheWidth: 1920),
          ),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [for (final a in [0.2, 0.0, 0.93, 1.0]) AppTheme.background.withValues(alpha: a)],
              stops: [0, 0.35, 0.85, 1],
            ),
          ),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(colors: [for (final a in [0.8, 0.0]) AppTheme.background.withValues(alpha: a)], stops: [0, 0.6]),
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
            child: _BannerDetails(item: item, small: size.width < 600),
          ),
        ),
      ]),
    );
  }
}
