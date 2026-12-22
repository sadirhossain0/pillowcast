import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/platform.dart';
import '../core/prefs.dart';
import '../core/updater.dart';
import '../core/plex_models.dart';
import '../state/app_model.dart';
import 'home.dart';
import 'library.dart';
import 'search.dart';
import 'settings.dart';
import 'sign_in.dart';
import 'theme.dart';
import 'widgets.dart';

/// Where the browsing area is.
sealed class Destination {
  const Destination();
  String get key;
}

class HomeDest extends Destination {
  const HomeDest();
  @override
  String get key => 'home';
}

class SearchDest extends Destination {
  const SearchDest();
  @override
  String get key => 'search';
}

class MixDest extends Destination {
  const MixDest();
  @override
  String get key => 'mix';
}

class PlaylistsDest extends Destination {
  const PlaylistsDest();
  @override
  String get key => 'playlists';
}

class SettingsDest extends Destination {
  const SettingsDest();
  @override
  String get key => 'settings';
}

class LibraryDest extends Destination {
  const LibraryDest(this.library);
  final PlexLibrary library;
  @override
  String get key => 'lib:${library.id}';
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  Destination dest = const HomeDest();

  @override
  void initState() {
    super.initState();
    // Once, after signing in: choose how bedtime works.
    if (!Prefs.instance.getBool(Prefs.didBedtimeSetup)) {
      Prefs.instance.setBool(Prefs.didBedtimeSetup, true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) showBedtimeSetup(context);
      });
    }
  }

  void go(Destination d) => setState(() => dest = d);

  Widget _page() => switch (dest) {
        HomeDest() => const HomeScreen(),
        SearchDest() => const SearchScreen(),
        MixDest() => const SleepMixScreen(),
        PlaylistsDest() => const PlaylistsScreen(),
        SettingsDest() => const SettingsScreen(),
        LibraryDest(:final library) => LibraryScreen(key: ValueKey(library.id), library: library),
      };

  @override
  Widget build(BuildContext context) {
    final wide = DevicePlatform.isTV || MediaQuery.sizeOf(context).width >= 900;
    final page = AnimatedSwitcher(
      duration: AppTheme.medium,
      switchInCurve: AppTheme.spring,
      transitionBuilder: (child, a) => FadeTransition(
        opacity: a,
        child: SlideTransition(position: Tween(begin: const Offset(0, 0.015), end: Offset.zero).animate(a), child: child),
      ),
      child: KeyedSubtree(key: ValueKey(dest.key), child: _page()),
    );
    final pageWithBanner = Stack(children: [
      Positioned.fill(child: page),
      const Positioned(right: 0, bottom: 0, child: UpdateBanner()),
    ]);
    if (wide) {
      return Scaffold(
        body: Row(children: [
          FocusTraversalGroup(child: _Sidebar(selected: dest, onSelect: go)),
          Expanded(child: FocusTraversalGroup(child: SafeArea(left: false, child: pageWithBanner))),
        ]),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(_title(dest)),
        actions: [
          IconButton(tooltip: 'Search', icon: const Icon(Icons.search), onPressed: () => go(const SearchDest())),
        ],
      ),
      drawer: Drawer(
        backgroundColor: AppTheme.surface,
        child: Builder(
          builder: (c) => _Sidebar(
            selected: dest,
            onSelect: (d) {
              Navigator.pop(c);
              go(d);
            },
          ),
        ),
      ),
      body: pageWithBanner,
    );
  }

  String _title(Destination d) => switch (d) {
        HomeDest() => 'Pillowcast',
        SearchDest() => 'Search',
        MixDest() => 'Sleep Mix',
        PlaylistsDest() => 'Playlists',
        SettingsDest() => 'Settings',
        LibraryDest(:final library) => library.title,
      };
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.selected, required this.onSelect});
  final Destination selected;
  final ValueChanged<Destination> onSelect;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppModel>();
    Widget item(Destination d, IconData icon, String label, {Widget? trailing, bool autofocus = false}) => _SideItem(
          icon: icon,
          label: label,
          selected: selected.key == d.key,
          trailing: trailing,
          autofocus: autofocus,
          onTap: () => onSelect(d),
        );
    return Container(
      width: 252,
      decoration: const BoxDecoration(
        color: Color(0xFF110F1E),
        border: Border(right: BorderSide(color: Color(0x14FFFFFF))),
      ),
      child: SafeArea(
        right: false,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
            child: Row(children: [
              const Logo(size: 34),
              const SizedBox(width: 12),
              Text('Pillowcast', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
            ]),
          ),
          Expanded(
            child: ListView(padding: const EdgeInsets.symmetric(horizontal: 10), children: [
              item(const HomeDest(), Icons.home_rounded, 'Home'),
              item(const SearchDest(), Icons.search_rounded, 'Search'),
              item(const MixDest(), Icons.bedtime_rounded, 'Sleep Mix'),
              item(const PlaylistsDest(), Icons.playlist_play_rounded, 'Playlists'),
              for (final s in app.servers) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 22, 14, 6),
                  child: Row(children: [
                    Expanded(
                      child: Text(s.name.toUpperCase(),
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: AppTheme.faint, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 1.1)),
                    ),
                    ServerDot(state: s),
                  ]),
                ),
                if (!s.isOnline && !s.isConnecting)
                  _SideItem(icon: Icons.refresh, label: 'Try Again', selected: false, onTap: () => app.reconnect(s.id)),
                for (final lib in s.libraries)
                  item(LibraryDest(lib), lib.type == 'show' ? Icons.tv_rounded : Icons.movie_rounded, lib.title),
              ],
            ]),
          ),
          const Divider(height: 1, color: Color(0x14FFFFFF)),
          Padding(
            padding: const EdgeInsets.all(10),
            child: Column(children: [
              if (app.profiles.length > 1)
                _SideItem(
                  icon: Icons.account_circle_rounded,
                  label: app.activeProfile?.title ?? 'Profiles',
                  selected: false,
                  onTap: () => showProfiles(context),
                ),
              item(const SettingsDest(), Icons.settings_rounded, 'Settings'),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _SideItem extends StatefulWidget {
  const _SideItem({required this.icon, required this.label, required this.selected, required this.onTap, this.trailing, this.autofocus = false});
  final IconData icon;
  final String label;
  final bool selected, autofocus;
  final VoidCallback onTap;
  final Widget? trailing;
  @override
  State<_SideItem> createState() => _SideItemState();
}

class _SideItemState extends State<_SideItem> {
  bool focus = false, hover = false;
  @override
  Widget build(BuildContext context) {
    final active = widget.selected;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          autofocus: widget.autofocus,
          borderRadius: BorderRadius.circular(10),
          onTap: widget.onTap,
          onFocusChange: (v) => setState(() => focus = v),
          onHover: (v) => setState(() => hover = v),
          child: AnimatedContainer(
            duration: AppTheme.fast,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              color: active ? AppTheme.accent.withValues(alpha: 0.16) : (hover ? const Color(0x0DFFFFFF) : Colors.transparent),
              border: Border.all(color: focus ? AppTheme.accent : Colors.transparent, width: 2),
            ),
            child: Row(children: [
              Icon(widget.icon, size: 21, color: active ? AppTheme.accent : AppTheme.subtle),
              const SizedBox(width: 14),
              Expanded(
                child: Text(widget.label,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontWeight: active ? FontWeight.w700 : FontWeight.w500, color: active ? Colors.white : const Color(0xDDFFFFFF))),
              ),
              ?widget.trailing,
            ]),
          ),
        ),
      ),
    );
  }
}

/// A small card in the corner once a downloaded update is ready.
class UpdateBanner extends StatefulWidget {
  const UpdateBanner({super.key});

  @override
  State<UpdateBanner> createState() => _UpdateBannerState();
}

class _UpdateBannerState extends State<UpdateBanner> {
  String? _dismissed;

  @override
  Widget build(BuildContext context) {
    final updater = context.watch<Updater>();
    final version = updater.readyVersion;
    if (updater.phase != UpdatePhase.ready || version == null || version == _dismissed) return const SizedBox.shrink();
    final windows = updater.platform == UpdatePlatform.windows;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Material(
          color: AppTheme.card,
          elevation: 8,
          borderRadius: BorderRadius.circular(14),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.download_for_offline_rounded, color: AppTheme.accent, size: 28),
              const SizedBox(width: 12),
              Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Pillowcast $version is ready', style: const TextStyle(fontWeight: FontWeight.w700)),
                Text(updater.message ?? (windows ? 'It installs the next time Pillowcast starts.' : 'Android asks before installing it.'),
                    style: const TextStyle(color: AppTheme.subtle, fontSize: 12)),
              ]),
              const SizedBox(width: 16),
              if (updater.releaseNotes != null) ...[
                TextButton(onPressed: () => showReleaseNotes(context, version, updater.releaseNotes!), child: const Text("What's New")),
                const SizedBox(width: 4),
              ],
              FilledButton(onPressed: updater.install, child: Text(windows ? 'Restart to Update' : 'Install')),
              IconButton(
                tooltip: 'Hide until next time',
                icon: const Icon(Icons.close, size: 18),
                onPressed: () => setState(() => _dismissed = version),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// The release's notes from GitHub: headings in bold, list items as bullets, the rest as written.
Future<void> showReleaseNotes(BuildContext context, String version, String notes) => showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: Text("What's new in $version"),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final line in releaseNoteLines(notes))
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(line.text, style: TextStyle(fontWeight: line.heading ? FontWeight.w700 : FontWeight.w400)),
                ),
            ]),
          ),
        ),
        actions: [TextButton(autofocus: true, onPressed: () => Navigator.pop(c), child: const Text('Close'))],
      ),
    );

/// Markdown release notes as plain lines: "#" headings flagged, "- " and "* " items as bullets,
/// **bold**, `code` and [links](…) reduced to their text.
List<({String text, bool heading})> releaseNoteLines(String notes) {
  final lines = <({String text, bool heading})>[];
  for (var line in notes.split('\n')) {
    line = line.trim();
    if (line.isEmpty) continue;
    var heading = false;
    if (line.startsWith('#')) {
      heading = true;
      line = line.replaceFirst(RegExp(r'^#+\s*'), '');
    } else if (line.startsWith('- ') || line.startsWith('* ')) {
      line = '•  ${line.substring(2)}';
    }
    line = line
        .replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]*\)'), (m) => m[1]!)
        .replaceAll('**', '')
        .replaceAll('`', '');
    lines.add((text: line, heading: heading));
  }
  return lines;
}
