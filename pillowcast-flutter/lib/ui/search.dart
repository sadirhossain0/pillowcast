import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/plex_models.dart';
import '../state/app_model.dart';
import 'person.dart';
import 'theme.dart';
import 'widgets.dart';

/// Searches every connected server at once.
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});
  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _field = TextEditingController();
  Timer? _debounce;
  List<PlexItem> results = [];
  bool searching = false;
  String _last = '';

  void _changed(String text) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () => _search(text.trim()));
  }

  Future<void> _search(String text) async {
    if (text == _last) return;
    _last = text;
    if (text.isEmpty) {
      setState(() => results = []);
      return;
    }
    setState(() => searching = true);
    final app = context.read<AppModel>();
    final found = <PlexItem>[];
    await Future.wait([
      for (final s in app.connectedServers) s.search(text).then(found.addAll).catchError((_) {}),
    ]);
    if (!mounted || text != _last) return;
    setState(() {
      results = found;
      searching = false;
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pad = pagePadding(context);
    return CustomScrollView(slivers: [
      SliverPadding(
        padding: EdgeInsets.fromLTRB(pad, 24, pad, 20),
        sliver: SliverToBoxAdapter(
          child: TextField(
            controller: _field,
            autofocus: true,
            onChanged: _changed,
            onSubmitted: (t) => _search(t.trim()),
            textInputAction: TextInputAction.search,
            style: const TextStyle(fontSize: 18),
            decoration: InputDecoration(
              hintText: 'Movies, shows and episodes',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: searching ? const Padding(padding: EdgeInsets.all(14), child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))) : null,
              filled: true,
              fillColor: AppTheme.card,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide.none),
            ),
          ),
        ),
      ),
      if (results.isEmpty && _last.isNotEmpty && !searching)
        SliverFillRemaining(hasScrollBody: false, child: StatusMessage(text: 'Nothing found for “$_last”.', icon: Icons.search_off))
      else
        PosterGrid(items: results),
    ]);
  }
}
