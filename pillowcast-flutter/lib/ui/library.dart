import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/bedtime.dart';
import '../core/links.dart';
import '../core/plex_models.dart';
import '../state/app_model.dart';
import 'manage.dart';
import 'nav.dart';
import 'person.dart';
import 'theme.dart';
import 'widgets.dart';

const _sorts = [
  ('titleSort', 'Title'),
  ('addedAt:desc', 'Recently Added'),
  ('originallyAvailableAt:desc', 'Release Date'),
  ('lastViewedAt:desc', 'Recently Watched'),
  ('audienceRating:desc', 'Rating'),
];

/// One library: every title, or its collections.
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key, required this.library});
  final PlexLibrary library;
  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  String sort = 'titleSort';
  bool unwatched = false;
  bool showCollections = false;
  List<PlexItem> items = [];
  List<PlexItem>? collections;
  int total = 0;
  bool loading = true, loadingMore = false;
  String? error;
  int _seen = -1;

  @override
  void didUpdateWidget(LibraryScreen old) {
    super.didUpdateWidget(old);
    if (old.library.id != widget.library.id) {
      showCollections = false;
      collections = null;
      _reload();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final r = context.watch<AppModel>().refreshID;
    if (r != _seen) {
      _seen = r;
      _reload();
    }
  }

  Future<void> _reload() async {
    setState(() {
      loading = true;
      error = null;
      items = [];
    });
    await _page(0);
  }

  Future<void> _page(int start) async {
    final server = context.read<AppModel>().serverById(widget.library.serverID);
    if (server == null) return;
    final key = '${widget.library.id}|$sort|$unwatched';
    try {
      final (page, count) = await server.libraryItems(widget.library.key, sort: sort, unwatchedOnly: unwatched, start: start, size: 90);
      if (!mounted || key != '${widget.library.id}|$sort|$unwatched') return;
      setState(() {
        items = [...items, ...page];
        total = count;
        loading = false;
        loadingMore = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          loading = false;
          loadingMore = false;
          error = e.toString();
        });
      }
    }
  }

  void _more() {
    if (loadingMore || loading || items.length >= total) return;
    loadingMore = true;
    _page(items.length);
  }

  Future<void> _loadCollections() async {
    final server = context.read<AppModel>().serverById(widget.library.serverID);
    final found = await server?.collections(widget.library.key).catchError((_) => <PlexItem>[]) ?? [];
    if (mounted) setState(() => collections = found);
  }

  @override
  Widget build(BuildContext context) {
    final pad = pagePadding(context);
    final app = context.watch<AppModel>();
    return CustomScrollView(slivers: [
      SliverPadding(
        padding: EdgeInsets.fromLTRB(pad, 24, pad, 16),
        sliver: SliverToBoxAdapter(
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 12,
            children: [
              Text(widget.library.title, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
              if (app.hasSeveralServers)
                Text(app.serverName(widget.library.serverID) ?? '', style: const TextStyle(color: AppTheme.faint)),
              const SizedBox(width: 12),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('All')),
                  ButtonSegment(value: true, label: Text('Collections')),
                ],
                selected: {showCollections},
                onSelectionChanged: (s) {
                  setState(() => showCollections = s.first);
                  if (showCollections && collections == null) _loadCollections();
                },
              ),
              if (!showCollections) ...[
                PopupMenuButton<String>(
                  tooltip: 'Sort',
                  initialValue: sort,
                  onSelected: (v) {
                    sort = v;
                    _reload();
                  },
                  itemBuilder: (_) => [for (final (k, t) in _sorts) PopupMenuItem(value: k, child: Text(t))],
                  child: Chip(avatar: const Icon(Icons.sort, size: 18), label: Text(_sorts.firstWhere((s) => s.$1 == sort).$2)),
                ),
                FilterChip(
                  label: const Text('Unwatched'),
                  selected: unwatched,
                  onSelected: (v) {
                    unwatched = v;
                    _reload();
                  },
                ),
                if (total > 0) Text('$total titles', style: const TextStyle(color: AppTheme.faint)),
              ],
              ManageLibraryButton(library: widget.library),
            ],
          ),
        ),
      ),
      if (showCollections)
        if (collections == null)
          const SliverFillRemaining(hasScrollBody: false, child: StatusMessage(text: 'Loading…', loading: true))
        else if (collections!.isEmpty)
          const SliverFillRemaining(hasScrollBody: false, child: StatusMessage(text: 'No collections in this library.', icon: Icons.collections_bookmark_outlined))
        else
          PosterGrid(items: collections!)
      else if (loading)
        const SliverFillRemaining(hasScrollBody: false, child: StatusMessage(text: 'Loading…', loading: true))
      else if (error != null)
        SliverFillRemaining(hasScrollBody: false, child: StatusMessage(text: error!, icon: Icons.cloud_off, action: 'Try Again', onAction: _reload))
      else if (items.isEmpty)
        SliverFillRemaining(
          hasScrollBody: false,
          child: StatusMessage(text: unwatched ? 'You\'ve watched everything here.' : 'This library is empty.', icon: Icons.movie_outlined),
        )
      else
        PosterGrid(items: items, onEnd: _more),
    ]);
  }
}

/// Video playlists from every server.
class PlaylistsScreen extends StatefulWidget {
  const PlaylistsScreen({super.key});
  @override
  State<PlaylistsScreen> createState() => _PlaylistsScreenState();
}

class _PlaylistsScreenState extends State<PlaylistsScreen> {
  List<PlexItem>? playlists;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final app = context.read<AppModel>();
    final found = <PlexItem>[];
    await Future.wait([for (final s in app.connectedServers) s.playlists().then(found.addAll).catchError((_) {})]);
    if (mounted) setState(() => playlists = found);
  }

  @override
  Widget build(BuildContext context) {
    final pad = pagePadding(context);
    return CustomScrollView(slivers: [
      SliverPadding(
        padding: EdgeInsets.fromLTRB(pad, 24, pad, 16),
        sliver: SliverToBoxAdapter(
          child: Text('Playlists', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
        ),
      ),
      if (playlists == null)
        const SliverFillRemaining(hasScrollBody: false, child: StatusMessage(text: 'Loading…', loading: true))
      else if (playlists!.isEmpty)
        const SliverFillRemaining(hasScrollBody: false, child: StatusMessage(text: 'No video playlists yet. Make one in Plex.', icon: Icons.playlist_play))
      else
        PosterGrid(items: playlists!),
    ]);
  }
}

/// Comfort shows to fall asleep to: random episodes, played privately, with a sleep timer.
class SleepMixScreen extends StatelessWidget {
  const SleepMixScreen({super.key});
  @override
  Widget build(BuildContext context) {
    final mix = SleepMix.shared;
    final app = context.watch<AppModel>();
    final pad = pagePadding(context);
    return ListenableBuilder(
      listenable: mix,
      builder: (context, _) => ListView(
        padding: EdgeInsets.fromLTRB(pad, 24, pad, 48),
        children: [
          Text('Sleep Mix', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          const Text(
            'Random episodes from a few comfort shows, so you don\'t have to choose at bedtime. '
            'They play privately, so your watch history and Continue Watching stay as they are.',
            style: TextStyle(color: AppTheme.subtle, height: 1.4),
          ),
          const SizedBox(height: 20),
          Wrap(spacing: 12, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
            PrimaryButton(
              autofocus: true,
              icon: Icons.bedtime,
              label: 'Start the Sleep Mix',
              onPressed: mix.shows.isEmpty ? null : () => play(context, PlayRequest.mix(mix.minutes)),
            ),
            const Text('Sleep timer:', style: TextStyle(color: AppTheme.subtle)),
            DropdownButton<int>(
              value: mix.minutes,
              underline: const SizedBox.shrink(),
              items: [
                const DropdownMenuItem(value: 0, child: Text('None')),
                for (final m in [15, 30, 45, 60, 90, 120]) DropdownMenuItem(value: m, child: Text(minutesText(m))),
              ],
              onChanged: (v) => mix.minutes = v ?? 60,
            ),
          ]),
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Only episodes you\'ve seen'),
            subtitle: const Text('No spoilers, and nothing new to stay awake for. Shows you haven\'t watched yet play any episode.'),
            value: mix.watchedOnly,
            onChanged: (v) => mix.watchedOnly = v,
          ),
          if (mix.blocked.isNotEmpty)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.block_rounded),
              title: Text('${mix.blocked.length} ${mix.blocked.length == 1 ? 'episode' : 'episodes'} left out'),
              trailing: TextButton(onPressed: mix.clearBlocked, child: const Text('Let them back in')),
            ),
          const SizedBox(height: 28),
          if (mix.shows.isEmpty)
            const StatusMessage(
              icon: Icons.nights_stay_outlined,
              text: 'Your Sleep Mix is empty.\nOpen a show you like falling asleep to and choose “Add to Sleep Mix”.',
            )
          else
            Wrap(spacing: 16, runSpacing: 16, children: [
              for (final show in mix.shows)
                SizedBox(
                  width: 150,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    FocusCard(
                      onTap: () => mix.remove(show),
                      child: AspectRatio(
                        aspectRatio: 2 / 3,
                        child: Stack(fit: StackFit.expand, children: [
                          NetImage(app.serverById(show.serverID)?.imageURL(show.thumb, 300, 450)),
                          const Positioned(
                            top: 6,
                            right: 6,
                            child: CircleAvatar(radius: 13, backgroundColor: Color(0xAA000000), child: Icon(Icons.close, size: 16)),
                          ),
                        ]),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(show.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                  ]),
                ),
            ]),
        ],
      ),
    );
  }
}
