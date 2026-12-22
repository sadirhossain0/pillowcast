import 'dart:convert';

import 'plex_api.dart';
import 'plex_models.dart';

// Looking after a server you own, as Plex's own app does: its settings, who's watching, and renaming,
// refreshing or deleting what's in its libraries.

String _text(Object? v) => v == null ? '' : '$v';
bool _flag(Object? v) => v == true || v == 1 || v == '1' || v == 'true';

/// One of a Plex Media Server's own settings.
class PlexSetting {
  PlexSetting({
    required this.id,
    required this.label,
    required this.summary,
    required this.type,
    required this.group,
    required this.hidden,
    required this.advanced,
    required this.value,
    required this.options,
  });

  factory PlexSetting.fromJson(Map<String, dynamic> j) => PlexSetting(
        id: _text(j['id']),
        label: _text(j['label']),
        summary: _text(j['summary']),
        type: j['type'] == null ? 'text' : _text(j['type']),
        group: _text(j['group']),
        hidden: _flag(j['hidden']),
        advanced: _flag(j['advanced']),
        value: _text(j['value']),
        options: parseOptions(_text(j['enumValues'])),
      );

  final String id, label, summary;

  /// "bool", "int", "double" or "text".
  final String type;
  final String group;
  final bool hidden, advanced;
  String value;

  /// The choices, as (value, title).
  final List<(String, String)> options;

  /// Plex writes choices as "0:Never|1:Always", or just "a|b".
  static List<(String, String)> parseOptions(String text) => [
        for (final part in text.split('|'))
          if (part.isNotEmpty)
            if (part.indexOf(':') case final colon when colon >= 0)
              (part.substring(0, colon), part.length > colon + 1 ? part.substring(colon + 1) : part.substring(0, colon))
            else
              (part, part),
      ];

  String get title => label.isEmpty ? id : label;
  bool get isOn => _flag(value);

  String get groupTitle => switch (group) {
        '' => 'Other',
        'butler' => 'Scheduled Tasks',
        'dlna' => 'DLNA',
        _ => group[0].toUpperCase() + group.substring(1),
      };

  /// Whether the text typed for a number setting is a number.
  bool accepts(String text) => switch (type) {
        'int' => int.tryParse(text) != null,
        'double' => double.tryParse(text) != null,
        _ => true,
      };

  bool matches(String words) {
    final w = words.toLowerCase();
    return title.toLowerCase().contains(w) || summary.toLowerCase().contains(w) || id.toLowerCase().contains(w);
  }
}

/// Something playing on the server right now, on any device.
class PlexSession {
  PlexSession({required this.sessionID, required this.title, required this.user, required this.player, required this.state});

  factory PlexSession.fromJson(Map<String, dynamic> j) {
    Map part(String key) => j[key] is Map ? j[key] as Map : const {};
    final player = part('Player');
    return PlexSession(
      sessionID: part('Session')['id']?.toString(),
      title: [j['grandparentTitle'], j['title']].whereType<String>().join(' · '),
      user: part('User')['title']?.toString() ?? 'Someone',
      player: (player['title'] ?? player['product'] ?? 'a player').toString(),
      state: (player['state'] ?? 'playing').toString(),
    );
  }

  /// What stopping it needs; null when the server doesn't say.
  final String? sessionID;
  final String title, user, player, state;
}

extension ManagedItem on PlexItem {
  /// Plex's number for this kind of item, which editing needs.
  int? get editType => const {'movie': 1, 'show': 2, 'season': 3, 'episode': 4, 'collection': 18}[type];

  bool get canBeManaged => isPlaylist || editType != null;

  /// What deleting this really does, for the confirmation.
  String get deleteWarning {
    switch (type) {
      case 'playlist':
        return 'This deletes the playlist. The videos in it stay in your library.';
      case 'collection':
        return 'This deletes the collection. The videos in it stay in your library.';
      case 'show' || 'season':
        final count = leafCount ?? 0;
        final what = count == 0 ? 'every episode file' : (count == 1 ? 'its 1 episode file' : 'all $count episode files');
        return 'This deletes $what from the server\'s disk. You can\'t undo it.';
    }
    final files = [for (final m in media) for (final p in m.parts) ?p.file];
    final what = files.length > 1 ? 'all ${files.length} of its files' : 'the video file';
    return ['This deletes $what from the server\'s disk. You can\'t undo it.', ...files.take(3)].join('\n\n');
  }
}

extension ManageServer on PlexServer {
  Future<List<Map<String, dynamic>>> _list(String path, String key) async {
    final body = await Http.data(url(path), token: token);
    final Object? j;
    try {
      j = jsonDecode(utf8.decode(body, allowMalformed: true));
    } on FormatException {
      throw PlexException('The server sent a response Pillowcast couldn\'t read.');
    }
    final container = j is Map ? j['MediaContainer'] : null;
    final found = container is Map ? container[key] : null;
    return found is List ? [for (final e in found.whereType<Map>()) e.cast<String, dynamic>()] : [];
  }

  Future<List<PlexSetting>> settings() async =>
      [for (final j in await _list('/:/prefs', 'Setting')) PlexSetting.fromJson(j)].where((s) => s.id.isNotEmpty && !s.hidden).toList();

  Future<void> changeSetting(String id, String value) => send('/:/prefs', [(id, value)], 'PUT');

  Future<List<PlexSession>> sessions() async =>
      [for (final j in await _list('/status/sessions', 'Metadata')) PlexSession.fromJson(j)];

  /// Plex shows [reason] on the other device.
  Future<void> stopSession(String id, String reason) =>
      send('/status/sessions/terminate', [('sessionId', id), ('reason', reason)]);

  /// Changes the title and summary shown in the library, and locks them so a refresh keeps them.
  /// The file on disk keeps its name.
  Future<void> edit(PlexItem item, {required String title, required String summary}) async {
    if (item.isPlaylist) {
      return send('/playlists/${item.ratingKey}', [('title', title), ('summary', summary)], 'PUT');
    }
    // Items in lists don't always say which library they're in.
    final section = item.librarySectionID ?? (await metadata(item.ratingKey)).librarySectionID;
    final type = item.editType;
    if (section == null || type == null) throw PlexException('This can\'t be edited.');
    await send('/library/sections/$section/all', [
      ('type', '$type'),
      ('id', item.ratingKey),
      ('title.value', title),
      ('title.locked', '1'),
      ('summary.value', summary),
      ('summary.locked', '1'),
    ], 'PUT');
  }

  /// Deletes a video, season or show with its files, or a playlist or collection without them.
  Future<void> delete(PlexItem item) async {
    final path = item.isPlaylist ? '/playlists/' : (item.isCollection ? '/library/collections/' : '/library/metadata/');
    try {
      await send('$path${item.ratingKey}', const [], 'DELETE');
    } on PlexException catch (e) {
      final status = e.status ?? 0;
      if (status < 400 || status >= 500 || status == 401 || status == 404) rethrow;
      throw PlexException(
        '$name didn\'t allow it (HTTP $status). Deleting has to be allowed on the server: '
        'Settings → Server Settings → Library → "Allow media deletion".',
        status: status,
      );
    }
  }

  Future<void> refreshMetadata(String ratingKey) => send('/library/metadata/$ratingKey/refresh', const [], 'PUT');
  Future<void> analyze(String ratingKey) => send('/library/metadata/$ratingKey/analyze', const [], 'PUT');

  /// Looks for new, moved and removed files. With [everything], also downloads all the details again.
  Future<void> scan(String section, {bool everything = false}) =>
      send('/library/sections/$section/refresh', [if (everything) ('force', '1')]);

  /// Forgets items whose files have gone.
  Future<void> emptyTrash(String section) => send('/library/sections/$section/emptyTrash', const [], 'PUT');
}
