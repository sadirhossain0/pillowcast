import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/bedtime.dart';
import '../core/links.dart';
import '../core/plex_api.dart';
import '../core/plex_models.dart';
import '../state/app_model.dart';
import 'manage.dart';
import 'nav.dart';
import 'person.dart';
import 'theme.dart';
import 'widgets.dart';

/// A movie, show, season, episode, collection or playlist, with what belongs to it.
class DetailScreen extends StatefulWidget {
  const DetailScreen({super.key, required this.item});
  final PlexItem item;
  @override
  State<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends State<DetailScreen> {
  late PlexItem item = widget.item;
  List<PlexItem> children = [];
  List<PlexItem> related = [];
  List<PlexItem> extras = [];
  bool loading = true;
  String? error;
  int _refreshSeen = -1;

  PlexServer? get server => context.read<AppModel>().serverFor(item);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final refresh = context.watch<AppModel>().refreshID;
    if (refresh != _refreshSeen) {
      _refreshSeen = refresh;
      _load();
    }
  }

  Future<void> _load() async {
    final s = server;
    if (s == null) {
      setState(() {
        loading = false;
        error = 'The server this is on isn\'t connected.';
      });
      return;
    }
    try {
      final isList = item.isCollection || item.isPlaylist;
      final full = isList ? item : await s.metadata(item.ratingKey);
      final kids = switch (full.type) {
        'show' || 'season' => await s.children(full.ratingKey),
        'collection' => await s.items(full.key.isNotEmpty ? full.key : '/library/collections/${full.ratingKey}/children'),
        'playlist' => await s.playlistItems(full.ratingKey),
        _ => <PlexItem>[],
      };
      if (!mounted) return;
      setState(() {
        item = full;
        children = kids;
        loading = false;
        error = null;
      });
      if (full.type == 'movie' || full.type == 'show') {
        final r = await s.related(full.ratingKey).catchError((_) => <PlexItem>[]);
        final x = await s.extras(full.ratingKey).catchError((_) => <PlexItem>[]);
        if (mounted) {
          setState(() {
            related = r;
            extras = x;
          });
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          loading = false;
          error = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppModel>();
    final s = app.serverFor(item);
    final pad = pagePadding(context);
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final backdrop = s?.imageURL(item.backdropPath ?? item.posterPath, 1600, 900);
    final poster = s?.imageURL(item.posterPath, 400, 600);

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(leading: const BackButton()),
      body: Stack(children: [
        Positioned.fill(
          child: ShaderMask(
            shaderCallback: (r) => const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.white, Colors.transparent],
              stops: [0.15, 0.75],
            ).createShader(r),
            blendMode: BlendMode.dstIn,
            child: Opacity(opacity: 0.45, child: NetImage(backdrop, cacheWidth: 1600)),
          ),
        ),
        if (loading && error == null)
          const StatusMessage(text: 'Loading…', loading: true)
        else if (error != null)
          StatusMessage(text: error!, icon: Icons.cloud_off, action: 'Try Again', onAction: () {
            setState(() => loading = true);
            _load();
          })
        else
          ListView(
            padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top + 64, bottom: 48),
            children: [
              Padding(
                padding: EdgeInsets.symmetric(horizontal: pad),
                child: Flex(
                  direction: wide ? Axis.horizontal : Axis.vertical,
                  crossAxisAlignment: wide ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                  children: [
                    Hero(
                      tag: 'poster-${item.id}',
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: SizedBox(
                          width: wide ? 220 : 150,
                          child: AspectRatio(
                            aspectRatio: item.type == 'episode' ? 16 / 9 : 2 / 3,
                            child: NetImage(item.type == 'episode' ? s?.imageURL(item.thumb, 560, 316) : poster),
                          ),
                        ),
                      ),
                    ),
                    SizedBox(width: wide ? 32 : 0, height: wide ? 0 : 20),
                    if (wide) Expanded(child: _header(app)) else _header(app),
                  ],
                ),
              ),
              _dozeBanner(app),
              if (item.summary?.isNotEmpty ?? false)
                Padding(
                  padding: EdgeInsets.fromLTRB(pad, 24, pad, 0),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 820),
                    child: Text(item.summary!, style: const TextStyle(color: Color(0xDDFFFFFF), height: 1.45, fontSize: 15)),
                  ),
                ),
              ..._sections(app),
            ],
          ),
      ]),
    );
  }

  Widget _header(AppModel app) {
    final meta = <String>[
      if (item.type == 'episode' && item.grandparentTitle != null) item.grandparentTitle!,
      if (item.episodeCode != null) item.episodeCode!,
      if (item.year != null) '${item.year}',
      if (item.contentRating != null) item.contentRating!,
      if (item.durationText != null && item.isPlayable) item.durationText!,
      if (item.type == 'show' && item.childCount != null) '${item.childCount} season${item.childCount == 1 ? '' : 's'}',
      if (item.audienceRating != null) '★ ${item.audienceRating!.toStringAsFixed(1)}',
      if (app.hasSeveralServers) app.serverName(item.serverID) ?? '',
    ].where((s) => s.isNotEmpty).toList();
    final mix = SleepMix.shared;
    final resumable = item.progress != null;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(
        item.type == 'season' ? '${item.parentTitle ?? ''} · ${item.title}' : item.title,
        style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800),
      ),
      if (item.tagline?.isNotEmpty ?? false) ...[
        const SizedBox(height: 4),
        Text(item.tagline!, style: const TextStyle(color: AppTheme.subtle, fontStyle: FontStyle.italic)),
      ],
      const SizedBox(height: 8),
      Text(meta.join('  ·  '), style: const TextStyle(color: AppTheme.subtle)),
      if (item.genres.isNotEmpty) ...[
        const SizedBox(height: 4),
        Text(item.genres.take(4).join(', '), style: const TextStyle(color: AppTheme.faint)),
      ],
      const SizedBox(height: 18),
      Wrap(spacing: 12, runSpacing: 12, children: [
        PrimaryButton(
          autofocus: true,
          icon: Icons.play_arrow_rounded,
          label: resumable ? 'Resume' : (item.isContainer ? 'Play Next Episode' : 'Play'),
          onPressed: () => playItem(context, item),
        ),
        if (resumable)
          SecondaryButton(
            icon: Icons.replay,
            label: 'From the Start',
            onPressed: () => play(context, PlayRequest(ratingKey: item.ratingKey, serverID: item.serverID, resume: false)),
          ),
        if (extras.any((e) => e.isTrailer))
          SecondaryButton(
            icon: Icons.movie_outlined,
            label: 'Trailer',
            onPressed: () => openItem(context, extras.firstWhere((e) => e.isTrailer)),
          ),
        if (item.isPlayable || item.isContainer)
          SecondaryButton(
            icon: item.isWatched ? Icons.remove_done : Icons.done_all,
            label: item.isWatched ? 'Mark Unwatched' : 'Mark Watched',
            onPressed: () => app.setWatched(item, !item.isWatched),
          ),
        if (item.type == 'show')
          SecondaryButton(
            icon: Icons.shuffle_rounded,
            label: 'Shuffle',
            // Random episodes of this show, one after another, played privately like the Sleep Mix.
            onPressed: () => play(
              context,
              PlayRequest(
                ratingKey: item.ratingKey,
                serverID: item.serverID,
                resume: false,
                isPrivate: true,
                shuffleShow: MixShow(serverID: item.serverID, ratingKey: item.ratingKey, title: item.title, thumb: item.thumb),
              ),
            ),
          ),
        if (item.type == 'show')
          ListenableBuilder(
            listenable: mix,
            builder: (_, _) => SecondaryButton(
              icon: mix.contains(item) ? Icons.bedtime : Icons.bedtime_outlined,
              label: mix.contains(item) ? 'In Sleep Mix' : 'Add to Sleep Mix',
              onPressed: () => mix.toggle(item),
            ),
          ),
        if (item.isPlayable || item.isContainer)
          SecondaryButton(
            icon: Icons.visibility_off_outlined,
            label: 'Play Privately',
            onPressed: () => playItem(context, item, isPrivate: true),
          ),
        if (canManage(app, item))
          SecondaryButton(
            icon: Icons.more_horiz,
            label: 'Manage',
            onPressed: () => showManageItem(context, item, onDeleted: () {
              if (mounted) Navigator.of(context).pop();
            }),
          ),
      ]),
    ]);
  }

  Widget _dozeBanner(AppModel app) {
    return ListenableBuilder(
      listenable: SleepJournal.shared,
      builder: (context, _) {
        final record = SleepJournal.shared.recordFor(item);
        if (record == null) return const SizedBox.shrink();
        final pad = pagePadding(context);
        return Padding(
          padding: EdgeInsets.fromLTRB(pad, 20, pad, 0),
          child: DozeCard(record: record),
        );
      },
    );
  }

  List<Widget> _sections(AppModel app) {
    final out = <Widget>[];
    if (item.type == 'show' && children.isNotEmpty) {
      out.add(Shelf(title: 'Seasons', children: [
        for (final season in children) PosterCard(item: season, width: 140, onTap: () => openItem(context, season)),
      ]));
    }
    if (item.type == 'season' || item.isPlaylist) {
      out.add(_EpisodeList(items: children, title: item.isPlaylist ? 'In This Playlist' : 'Episodes'));
    }
    if (item.isCollection && children.isNotEmpty) {
      out.add(Shelf(title: 'In This Collection', children: [
        for (final c in children) PosterCard(item: c, onTap: () => openItem(context, c)),
      ]));
    }
    if (item.roles.isNotEmpty) {
      out.add(Shelf(title: 'Cast', children: [
        for (final role in item.roles.take(24)) _CastCard(role: role, item: item),
      ]));
    }
    if (extras.isNotEmpty) {
      out.add(Shelf(title: 'Trailers & Extras', children: [
        for (final x in extras) LandscapeCard(item: x, width: 260, subtitle: x.extraLabel, onTap: () => openItem(context, x)),
      ]));
    }
    if (related.isNotEmpty) {
      out.add(Shelf(title: 'More Like This', children: [
        for (final r in related) PosterCard(item: r, onTap: () => openItem(context, r)),
      ]));
    }
    final facts = <(String, String)>[
      if (item.directors.isNotEmpty) ('Directed by', item.directors.join(', ')),
      if (item.writers.isNotEmpty) ('Written by', item.writers.take(4).join(', ')),
      if (item.studio != null) ('Studio', item.studio!),
      if (item.media.isNotEmpty && item.media.first.videoResolution != null)
        ('Video', '${item.media.first.videoResolution!.toUpperCase()} ${item.media.first.videoCodec?.toUpperCase() ?? ''}'),
    ];
    if (facts.isNotEmpty) {
      final pad = pagePadding(context);
      out.add(Padding(
        padding: EdgeInsets.fromLTRB(pad, 28, pad, 0),
        child: Wrap(spacing: 40, runSpacing: 14, children: [
          for (final (k, v) in facts)
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(k, style: const TextStyle(color: AppTheme.faint, fontSize: 12)),
              const SizedBox(height: 2),
              Text(v),
            ]),
        ]),
      ));
    }
    return out;
  }
}

class _CastCard extends StatelessWidget {
  const _CastCard({required this.role, required this.item});
  final PlexRole role;
  final PlexItem item;
  @override
  Widget build(BuildContext context) {
    final s = context.read<AppModel>().serverFor(item);
    return SizedBox(
      width: 110,
      child: Column(children: [
        FocusCard(
          radius: 55,
          onTap: role.tagID == null
              ? null
              : () => Navigator.of(context).push(fadeRoute(PersonScreen(role: role, serverID: item.serverID))),
          child: SizedBox(
            width: 96,
            height: 96,
            child: NetImage(
              s?.imageURL(role.thumb, 200, 200),
              placeholder: Container(
                color: AppTheme.card,
                alignment: Alignment.center,
                child: Text(role.name.isEmpty ? '?' : role.name[0], style: const TextStyle(fontSize: 30, color: AppTheme.faint)),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(role.name, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        if (role.character != null)
          Text(role.character!, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: const TextStyle(color: AppTheme.subtle, fontSize: 12)),
      ]),
    );
  }
}

/// Episodes of a season, or a playlist's videos, as a list with pictures and summaries.
class _EpisodeList extends StatelessWidget {
  const _EpisodeList({required this.items, required this.title});
  final List<PlexItem> items;
  final String title;
  @override
  Widget build(BuildContext context) {
    final pad = pagePadding(context);
    final app = context.read<AppModel>();
    final narrow = MediaQuery.sizeOf(context).width < 600;
    return Padding(
      padding: EdgeInsets.fromLTRB(pad, 28, pad, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 12),
        for (final ep in items)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: FocusCard(
              onTap: () => play(context, PlayRequest(ratingKey: ep.ratingKey, serverID: ep.serverID)),
              onLongPress: () => openItem(context, ep),
              child: Container(
                color: AppTheme.card,
                padding: const EdgeInsets.all(10),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox(
                      width: narrow ? 130 : 220,
                      child: AspectRatio(
                        aspectRatio: 16 / 9,
                        child: Stack(fit: StackFit.expand, children: [
                          NetImage(app.serverFor(ep)?.imageURL(ep.landscapePath, 440, 248)),
                          if (ep.progress != null) Positioned(left: 0, right: 0, bottom: 0, child: ProgressLine(ep.progress!)),
                          const Center(child: Icon(Icons.play_circle_fill, size: 36, color: Color(0xCCFFFFFF))),
                        ]),
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Expanded(
                          child: Text(
                            ep.type == 'episode' ? '${ep.index ?? ''}. ${ep.title}' : ep.cardTitle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                          ),
                        ),
                        if (ep.isWatched) const Icon(Icons.check_circle, size: 18, color: AppTheme.accent),
                      ]),
                      const SizedBox(height: 4),
                      Text(
                        [ep.type == 'episode' && ep.grandparentTitle != null && title != 'Episodes' ? ep.cardSubtitle : null, ep.remainingText ?? ep.durationText]
                            .whereType<String>()
                            .join('  ·  '),
                        style: const TextStyle(color: AppTheme.subtle, fontSize: 12),
                      ),
                      if (!narrow && (ep.summary?.isNotEmpty ?? false)) ...[
                        const SizedBox(height: 6),
                        Text(ep.summary!, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xBBFFFFFF), height: 1.35)),
                      ],
                    ]),
                  ),
                ]),
              ),
            ),
          ),
      ]),
    );
  }
}

/// "You dozed off here": resume from the last moment you were awake.
class DozeCard extends StatelessWidget {
  const DozeCard({super.key, required this.record, this.onDismiss});
  final DozeRecord record;
  final VoidCallback? onDismiss;
  @override
  Widget build(BuildContext context) {
    final app = context.read<AppModel>();
    final what = [record.item.title, record.item.code].whereType<String>().join(' · ');
    final slept = record.sleptThrough.isEmpty
        ? ''
        : record.needsAnswer
            ? ' ${record.sleptSummary[0].toUpperCase()}${record.sleptSummary.substring(1)} played while you slept.'
            : '';
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(colors: [AppTheme.accentDeep.withValues(alpha: 0.35), AppTheme.glow.withValues(alpha: 0.12)]),
        border: Border.all(color: AppTheme.accent.withValues(alpha: 0.35)),
      ),
      child: Row(children: [
        const Icon(Icons.nights_stay_rounded, color: AppTheme.accent, size: 30),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('You dozed off ${record.whenText()}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const SizedBox(height: 2),
            Text('$what, at ${formatTime(record.position)}.$slept', style: const TextStyle(color: AppTheme.subtle)),
          ]),
        ),
        const SizedBox(width: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          PrimaryButton(
            icon: Icons.play_arrow_rounded,
            label: 'Pick Up There',
            onPressed: () async {
              final req = await app.resumeDoze(record);
              if (context.mounted) unawaited(play(context, req));
            },
          ),
          if (record.needsAnswer)
            SecondaryButton(
              icon: Icons.done_all,
              label: 'They Count',
              onPressed: () => SleepJournal.shared.update(record.id, (r) => r.answered = true),
            ),
          IconButton(
            tooltip: 'Dismiss',
            icon: const Icon(Icons.close),
            onPressed: onDismiss ?? () => SleepJournal.shared.update(record.id, (r) => r.bannerDismissed = true),
          ),
        ]),
      ]),
    );
  }
}
