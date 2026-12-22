import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/manage.dart';
import '../core/plex_api.dart';
import '../core/plex_models.dart';
import '../state/app_model.dart';
import 'theme.dart';
import 'widgets.dart';

bool canManage(AppModel app, PlexItem item) => item.canBeManaged && (app.serverFor(item)?.owned ?? false);

/// Runs a change on a server, then says how it went.
Future<bool> _run(AppModel app, Future<void> Function() work, {String? success}) async {
  try {
    await work();
    if (success != null) app.notice(success);
    return true;
  } catch (e) {
    app.notice('$e');
    return false;
  }
}

Future<bool> _confirm(BuildContext context, {required String title, required String text, required String action}) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(text)),
        actions: [
          // The safe choice has the focus, for a remote or keyboard.
          TextButton(autofocus: true, onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.offline, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(c, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

enum _ItemAction { edit, refresh, analyze, delete }

/// Edit, refresh and delete, for an item on a server you own. [onDeleted] runs once it's gone.
Future<void> showManageItem(BuildContext context, PlexItem item, {VoidCallback? onDeleted}) async {
  final app = context.read<AppModel>();
  final server = app.serverFor(item);
  if (server == null || !canManage(app, item)) return;
  final isList = item.isPlaylist || item.isCollection;
  final action = await showDialog<_ItemAction>(
    context: context,
    builder: (c) {
      Widget option(_ItemAction a, IconData icon, String text, {Color? color}) => ListTile(
            leading: Icon(icon, color: color),
            title: Text(text, style: TextStyle(color: color)),
            onTap: () => Navigator.pop(c, a),
          );
      return SimpleDialog(title: Text(item.cardTitle), children: [
        option(_ItemAction.edit, Icons.edit_outlined, 'Edit Title and Summary'),
        if (!isList) option(_ItemAction.refresh, Icons.sync, 'Refresh Metadata'),
        if (!isList) option(_ItemAction.analyze, Icons.query_stats, 'Analyze'),
        option(_ItemAction.delete, Icons.delete_outline, 'Delete…', color: AppTheme.offline),
      ]);
    },
  );
  if (action == null || !context.mounted) return;
  switch (action) {
    case _ItemAction.edit:
      await showDialog<void>(context: context, builder: (_) => _EditDialog(item: item, server: server));
    case _ItemAction.refresh:
      await _run(app, () => server.refreshMetadata(item.ratingKey),
          success: 'Plex is getting fresh details for "${item.title}". They\'ll show up in a moment.');
    case _ItemAction.analyze:
      await _run(app, () => server.analyze(item.ratingKey), success: 'Plex is analyzing "${item.title}".');
    case _ItemAction.delete:
      final sure = await _confirm(context, title: 'Delete "${item.cardTitle}"?', text: item.deleteWarning, action: 'Delete');
      if (!sure) return;
      if (await _run(app, () => server.delete(item), success: '"${item.cardTitle}" was deleted.')) {
        onDeleted?.call();
        app.refresh();
      }
  }
}

/// Scan, refresh and empty the trash, for a library on a server you own.
class ManageLibraryButton extends StatelessWidget {
  const ManageLibraryButton({super.key, required this.library});
  final PlexLibrary library;

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppModel>();
    final server = app.serverById(library.serverID);
    if (server == null || !server.owned) return const SizedBox.shrink();
    return PopupMenuButton<int>(
      tooltip: 'Manage library',
      icon: const Icon(Icons.more_horiz),
      itemBuilder: (_) => const [
        PopupMenuItem(value: 0, child: Text('Scan Library Files')),
        PopupMenuItem(value: 1, child: Text('Refresh All Metadata')),
        PopupMenuItem(value: 2, child: Text('Empty Trash…')),
      ],
      onSelected: (choice) async {
        switch (choice) {
          case 0:
            await _run(app, () => server.scan(library.key), success: 'Plex is looking for new files in ${library.title}.');
          case 1:
            await _run(app, () => server.scan(library.key, everything: true),
                success: 'Plex is getting fresh details for everything in ${library.title}. A big library can take a while.');
          case 2:
            final sure = await _confirm(
              context,
              title: 'Empty the trash in ${library.title}?',
              text: 'Plex forgets items whose files are missing. If a drive is only unplugged, connect it first.',
              action: 'Empty Trash',
            );
            if (sure && await _run(app, () => server.emptyTrash(library.key), success: 'The trash is empty.')) app.refresh();
        }
      },
    );
  }
}

class _EditDialog extends StatefulWidget {
  const _EditDialog({required this.item, required this.server});
  final PlexItem item;
  final PlexServer server;
  @override
  State<_EditDialog> createState() => _EditDialogState();
}

class _EditDialogState extends State<_EditDialog> {
  late final _title = TextEditingController(text: widget.item.title);
  late final _summary = TextEditingController(text: widget.item.summary ?? '');
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _summary.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final title = _title.text.trim();
    if (title.isEmpty) return setState(() => _error = 'It needs a title.');
    final app = context.read<AppModel>();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.server.edit(widget.item, title: title, summary: _summary.text);
      app.refresh();
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text('Edit "${widget.item.title}"'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const SizedBox(height: 6),
              TextField(controller: _title, autofocus: true, decoration: const InputDecoration(labelText: 'Title')),
              const SizedBox(height: 14),
              TextField(controller: _summary, minLines: 3, maxLines: 7, decoration: const InputDecoration(labelText: 'Summary')),
              const SizedBox(height: 12),
              Text(
                widget.item.isPlaylist
                    ? 'Everyone who can see this playlist sees the change.'
                    : 'This changes what Plex shows, for everyone who uses the server. The file on disk keeps its name.',
                style: const TextStyle(color: AppTheme.subtle, fontSize: 12),
              ),
              if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: const TextStyle(color: AppTheme.offline))),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: _saving ? null : _save, child: const Text('Save')),
        ],
      );
}

/// What's playing on a server you own, and all of the server's own settings.
class ServerSettingsScreen extends StatefulWidget {
  const ServerSettingsScreen({super.key, required this.server});
  final PlexServer server;
  @override
  State<ServerSettingsScreen> createState() => _ServerSettingsScreenState();
}

class _ServerSettingsScreenState extends State<ServerSettingsScreen> {
  List<PlexSetting>? _settings;
  List<PlexSession> _sessions = [];
  String? _error;
  String _search = '';
  bool _advanced = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
    _loadSessions();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => _loadSessions());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final found = await widget.server.settings();
      if (mounted) setState(() => _settings = found);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _loadSessions() async {
    try {
      final found = await widget.server.sessions();
      if (mounted) setState(() => _sessions = found);
    } catch (_) {}
  }

  Future<void> _change(PlexSetting setting, String value) async {
    final app = context.read<AppModel>();
    if (!setting.accepts(value)) return app.notice('"${setting.title}" has to be a number.');
    if (await _run(app, () => widget.server.changeSetting(setting.id, value)) && mounted) {
      setState(() => setting.value = value);
    }
  }

  Future<void> _stop(PlexSession session) async {
    final app = context.read<AppModel>();
    final id = session.sessionID;
    if (id == null) return app.notice('This player can\'t be stopped from here.');
    try {
      await widget.server.stopSession(id, 'Stopped by the server\'s owner.');
      if (mounted) setState(() => _sessions.remove(session));
    } catch (_) {
      app.notice('Couldn\'t stop it. Stopping other players needs Plex Pass.');
    }
  }

  Future<void> _type(PlexSetting setting) async {
    final field = TextEditingController(text: setting.value);
    final typed = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(setting.title),
        content: TextField(controller: field, autofocus: true, onSubmitted: (v) => Navigator.pop(c, v)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, field.text), child: const Text('Save')),
        ],
      ),
    );
    if (typed != null && typed != setting.value && mounted) await _change(setting, typed);
  }

  Widget _row(PlexSetting s) {
    final summary = s.summary.isEmpty ? null : Text(s.summary, style: const TextStyle(color: AppTheme.subtle));
    if (s.type == 'bool') {
      return SwitchListTile(title: Text(s.title), subtitle: summary, value: s.isOn, onChanged: (v) => _change(s, v ? 'true' : 'false'));
    }
    if (s.options.isNotEmpty) {
      final known = s.options.any((o) => o.$1 == s.value);
      return ListTile(
        title: Text(s.title),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          ?summary,
          DropdownButton<String>(
            value: s.value,
            isExpanded: true,
            underline: const SizedBox.shrink(),
            items: [
              if (!known) DropdownMenuItem(value: s.value, child: Text(s.value.isEmpty ? 'Not set' : s.value)),
              for (final (v, t) in s.options) DropdownMenuItem(value: v, child: Text(t, overflow: TextOverflow.ellipsis)),
            ],
            onChanged: (v) {
              if (v != null && v != s.value) _change(s, v);
            },
          ),
        ]),
      );
    }
    return ListTile(
      title: Text(s.title),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        ?summary,
        const SizedBox(height: 2),
        Text(s.value.isEmpty ? 'Not set' : s.value, style: const TextStyle(color: AppTheme.accent)),
      ]),
      trailing: const Icon(Icons.edit_outlined, size: 18),
      onTap: () => _type(s),
    );
  }

  Widget _heading(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 26, 16, 4),
        child: Text(text.toUpperCase(),
            style: const TextStyle(color: AppTheme.accent, fontWeight: FontWeight.w700, letterSpacing: 1.2, fontSize: 12)),
      );

  @override
  Widget build(BuildContext context) {
    final words = _search.trim();
    final shown = [
      for (final s in _settings ?? const <PlexSetting>[])
        if (words.isEmpty ? (_advanced || !s.advanced) : s.matches(words)) s,
    ];
    final groups = <String, List<PlexSetting>>{};
    for (final s in shown) {
      groups.putIfAbsent(s.groupTitle, () => []).add(s);
    }
    final rows = <Widget>[
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Text('These belong to the Plex server itself, so a change affects everyone who uses it.',
            style: TextStyle(color: AppTheme.subtle)),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: TextField(
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Find a setting'),
          onChanged: (v) => setState(() => _search = v),
        ),
      ),
      SwitchListTile(title: const Text('Show advanced settings'), value: _advanced, onChanged: (v) => setState(() => _advanced = v)),
      if (words.isEmpty) ...[
        _heading('Playing Now'),
        if (_sessions.isEmpty) const ListTile(title: Text('Nothing is playing on this server.', style: TextStyle(color: AppTheme.subtle))),
        for (final s in _sessions)
          ListTile(
            title: Text(s.title),
            subtitle: Text('${s.user} on ${s.player}${s.state == 'paused' ? ', paused' : ''}', style: const TextStyle(color: AppTheme.subtle)),
            trailing: OutlinedButton(onPressed: () => _stop(s), child: const Text('Stop')),
          ),
      ],
      if (_error != null)
        StatusMessage(text: _error!, icon: Icons.cloud_off, action: 'Try Again', onAction: _load)
      else if (_settings == null)
        const StatusMessage(text: 'Loading…', loading: true)
      else if (groups.isEmpty)
        const ListTile(title: Text('No settings match.', style: TextStyle(color: AppTheme.subtle))),
      for (final MapEntry(:key, :value) in groups.entries) ...[
        _heading(key),
        for (final s in value) KeyedSubtree(key: ValueKey(s.id), child: _row(s)),
      ],
    ];
    return Scaffold(
      appBar: AppBar(leading: const BackButton(), title: Text(widget.server.name)),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: ListView.builder(padding: const EdgeInsets.only(bottom: 48), itemCount: rows.length, itemBuilder: (_, i) => rows[i]),
        ),
      ),
    );
  }
}
