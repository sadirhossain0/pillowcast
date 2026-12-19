import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/plex_models.dart';
import '../state/app_model.dart';
import 'nav.dart';
import 'widgets.dart';

/// Everything on a server with this actor in it.
class PersonScreen extends StatefulWidget {
  const PersonScreen({super.key, required this.role, required this.serverID});
  final PlexRole role;
  final String serverID;
  @override
  State<PersonScreen> createState() => _PersonScreenState();
}

class _PersonScreenState extends State<PersonScreen> {
  List<PlexItem>? items;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final app = context.read<AppModel>();
    final server = app.serverById(widget.serverID);
    final found = <PlexItem>[];
    if (server != null && widget.role.tagID != null) {
      for (final lib in app.libraries.where((l) => l.serverID == server.machineID)) {
        try {
          found.addAll(await server.itemsWithActor(lib.key, widget.role.tagID!));
        } catch (_) {}
      }
    }
    found.sort((a, b) => (b.year ?? 0).compareTo(a.year ?? 0));
    if (mounted) setState(() => items = found);
  }

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppModel>();
    final photo = app.serverById(widget.serverID)?.imageURL(widget.role.thumb, 240, 240);
    final pad = pagePadding(context);
    return Scaffold(
      appBar: AppBar(title: Text(widget.role.name)),
      body: items == null
          ? const StatusMessage(text: 'Loading…', loading: true)
          : CustomScrollView(slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(pad, 8, pad, 20),
                sliver: SliverToBoxAdapter(
                  child: Row(children: [
                    ClipOval(child: SizedBox(width: 96, height: 96, child: NetImage(photo))),
                    const SizedBox(width: 20),
                    Expanded(
                      child: Text(
                        items!.isEmpty ? 'Nothing with ${widget.role.name} in your libraries.' : '${items!.length} in your libraries',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ]),
                ),
              ),
              PosterGrid(items: items!),
            ]),
    );
  }
}

/// Posters in a grid that fits the window, as a sliver.
class PosterGrid extends StatelessWidget {
  const PosterGrid({super.key, required this.items, this.onEnd});
  final List<PlexItem> items;
  /// Called near the end, to load the next page.
  final VoidCallback? onEnd;
  @override
  Widget build(BuildContext context) {
    final pad = pagePadding(context);
    final width = MediaQuery.sizeOf(context).width;
    final cardWidth = width < 600 ? 110.0 : 160.0;
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(pad, 0, pad, 40),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: cardWidth + 20,
          mainAxisSpacing: 18,
          crossAxisSpacing: 16,
          childAspectRatio: cardWidth / (cardWidth * 1.5 + 48),
        ),
        delegate: SliverChildBuilderDelegate(
          (context, i) {
            if (i >= items.length - 12) onEnd?.call();
            final item = items[i];
            return PosterCard(item: item, width: cardWidth + 20, onTap: () => openItem(context, item));
          },
          childCount: items.length,
        ),
      ),
    );
  }
}
