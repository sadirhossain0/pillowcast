import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import 'plex_models.dart';
import 'prefs.dart';

/// Who is asking: every request carries these headers so the server and plex.tv know the app and device.
class PlexIdentity {
  static const product = 'Pillowcast';
  static String version = '1.0.0';
  /// plex.tv, or a test server standing in for it.
  static String plexTv = 'https://plex.tv';
  static String appPlexTv = 'https://app.plex.tv';
  static http.Client client = http.Client();
  static String deviceKind = 'Desktop';

  static String get clientIdentifier {
    const key = 'plexClientIdentifier';
    final existing = Prefs.instance.getStringOrNull(key);
    if (existing != null && existing.isNotEmpty) return existing;
    final id = const Uuid().v4();
    Prefs.instance.setString(key, id);
    return id;
  }

  static String get platform => switch (Platform.operatingSystem) {
        'windows' => 'Windows',
        'android' => 'Android',
        'linux' => 'Linux',
        'macos' => 'macOS',
        _ => Platform.operatingSystem,
      };

  /// Header values must be plain ASCII.
  static String get deviceName {
    String raw;
    try {
      raw = Platform.localHostname;
    } catch (_) {
      raw = '';
    }
    final ascii = raw.replaceAll('\u2019', "'").replaceAll(RegExp(r'[^\x20-\x7E]'), '');
    return ascii.isEmpty ? '$platform $deviceKind' : ascii;
  }

  static Map<String, String> get headers => {
        'Accept': 'application/json',
        'X-Plex-Client-Identifier': clientIdentifier,
        'X-Plex-Product': product,
        'X-Plex-Version': version,
        'X-Plex-Platform': platform,
        'X-Plex-Platform-Version': Platform.operatingSystemVersion.replaceAll(RegExp(r'[^\x20-\x7E]'), ''),
        'X-Plex-Device': deviceKind,
        'X-Plex-Device-Name': deviceName,
        'X-Plex-Provides': 'player',
      };
}

class PlexException implements Exception {
  final String message;
  final int? status;
  PlexException(this.message, {this.status});
  factory PlexException.http(int code) => PlexException(
        code == 401 ? 'Your Plex sign-in has expired. Please sign in again.' : 'The server answered with an error (HTTP $code).',
        status: code,
      );
  @override
  String toString() => message;
}

String encodeQuery(List<(String, String)> items) =>
    items.map((e) => '${Uri.encodeQueryComponent(e.$1)}=${Uri.encodeQueryComponent(e.$2)}').join('&');

class Http {
  static Future<Uint8List> data(
    Uri url, {
    String method = 'GET',
    String? token,
    Duration timeout = const Duration(seconds: 20),
    Map<String, String> extraHeaders = const {},
  }) async {
    final headers = {...PlexIdentity.headers, ...extraHeaders};
    if (token != null) headers['X-Plex-Token'] = token;
    final request = http.Request(method, url)..headers.addAll(headers);
    final http.StreamedResponse response;
    try {
      response = await PlexIdentity.client.send(request).timeout(timeout);
    } on TimeoutException {
      throw PlexException('The server took too long to answer.');
    } on SocketException catch (e) {
      throw PlexException('Couldn\'t reach the server (${e.osError?.message ?? e.message}).');
    } on http.ClientException catch (e) {
      throw PlexException('Couldn\'t reach the server (${e.message}).');
    }
    final body = await response.stream.toBytes().timeout(timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) throw PlexException.http(response.statusCode);
    return body;
  }

  static Future<dynamic> json(Uri url, {String method = 'GET', String? token, Duration? timeout}) async {
    final body = await data(url, method: method, token: token, timeout: timeout ?? const Duration(seconds: 20));
    if (body.isEmpty) return const <String, dynamic>{};
    try {
      return jsonDecode(utf8.decode(body, allowMalformed: true));
    } on FormatException {
      throw PlexException('The server sent a response Pillowcast couldn\'t read.');
    }
  }
}

/// plex.tv: sign-in, the account's servers, Plex Home profiles.
class PlexTV {
  /// [strong] PINs are long codes for the browser sign-in; short ones are typed at plex.tv/link (TVs).
  static Future<PlexPin> createPin({bool strong = true}) async {
    final j = await Http.json(Uri.parse('${PlexIdentity.plexTv}/api/v2/pins${strong ? '?strong=true' : ''}'), method: 'POST');
    return PlexPin.fromJson((j as Map).cast());
  }

  static Future<PlexPin> checkPin(int id) async {
    final j = await Http.json(Uri.parse('${PlexIdentity.plexTv}/api/v2/pins/$id'));
    return PlexPin.fromJson((j as Map).cast());
  }

  static Uri authURL(String code) => Uri.parse('${PlexIdentity.appPlexTv}/auth#?${encodeQuery([
            ('clientID', PlexIdentity.clientIdentifier),
            ('code', code),
            ('context[device][product]', PlexIdentity.product),
          ])}');

  static Future<PlexUser> user(String token) async {
    final j = await Http.json(Uri.parse('${PlexIdentity.plexTv}/api/v2/user'), token: token);
    return PlexUser.fromJson((j as Map).cast());
  }

  static Future<List<PlexResource>> resources(String token) async {
    final j = await Http.json(
      Uri.parse('${PlexIdentity.plexTv}/api/v2/resources?includeHttps=1&includeRelay=1&includeIPv6=1'),
      token: token,
    );
    if (j is! List) return const [];
    final out = <PlexResource>[];
    for (final r in j.whereType<Map>()) {
      try {
        out.add(PlexResource.fromJson(r.cast()));
      } catch (_) {}
    }
    return out;
  }

  /// The account's Plex Home profiles: v2 JSON, falling back to the older XML endpoint.
  static Future<List<PlexHomeUser>> homeUsers(String token) async {
    try {
      final j = await Http.json(Uri.parse('${PlexIdentity.plexTv}/api/v2/home/users'), token: token);
      final users = (j is Map ? j['users'] : null);
      if (users is List && users.isNotEmpty) {
        return users.whereType<Map>().map((u) => PlexHomeUser.fromJson(u.cast())).toList();
      }
    } catch (_) {}
    final body = await Http.data(Uri.parse('${PlexIdentity.plexTv}/api/home/users'), token: token);
    final text = utf8.decode(body, allowMalformed: true);
    try {
      final j = jsonDecode(text);
      final users = j is Map ? j['users'] : null;
      if (users is List) return users.whereType<Map>().map((u) => PlexHomeUser.fromJson(u.cast())).toList();
    } catch (_) {}
    return xmlElements(text, 'User').map(PlexHomeUser.fromJson).toList();
  }

  /// Switches to another Plex Home profile and returns that profile's token.
  static Future<String> switchHomeUser(PlexHomeUser user, String? pin, String token) async {
    final suffix = (pin == null || pin.isEmpty) ? '' : '?${encodeQuery([('pin', pin)])}';
    final endpoints = [
      '${PlexIdentity.plexTv}/api/v2/home/users/${user.uuid}/switch',
      '${PlexIdentity.plexTv}/api/home/users/${user.id}/switch',
    ];
    Object lastError = PlexException('Plex didn\'t switch profiles.');
    for (final endpoint in endpoints) {
      try {
        final body = await Http.data(Uri.parse(endpoint + suffix), method: 'POST', token: token);
        final found = _extractToken(utf8.decode(body, allowMalformed: true));
        if (found != null) return found;
      } on PlexException catch (e) {
        if (const [401, 403, 422].contains(e.status)) {
          throw PlexException((pin ?? '').isEmpty ? '${user.title} is protected with a PIN.' : 'That PIN isn\'t right.');
        }
        lastError = e;
      }
    }
    throw lastError;
  }

  static String? _extractToken(String text) {
    try {
      final j = jsonDecode(text);
      if (j is Map) {
        for (final k in ['authToken', 'authenticationToken']) {
          final v = j[k];
          if (v is String && v.isNotEmpty) return v;
        }
      }
    } catch (_) {}
    for (final e in xmlElements(text, null)) {
      final v = e['authenticationToken'] ?? e['authToken'];
      if (v != null && v.isNotEmpty) return v;
    }
    return null;
  }
}

/// The attributes of each element named [name] (any element when null) in a small XML document.
List<Map<String, String>> xmlElements(String xml, String? name) {
  final tag = RegExp(r'<([A-Za-z_][\w:.-]*)((?:\s+[\w:.-]+\s*=\s*"[^"]*")*)\s*/?>');
  final attr = RegExp(r'([\w:.-]+)\s*=\s*"([^"]*)"');
  String unescape(String s) => s
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&amp;', '&');
  return [
    for (final m in tag.allMatches(xml))
      if (name == null || m.group(1) == name)
        {for (final a in attr.allMatches(m.group(2) ?? '')) a.group(1)!: unescape(a.group(2)!)},
  ];
}

enum StreamQuality {
  original('Maximum (play the original file)', null, '3840x2160'),
  mbps20('20 Mbps, 1080p', 20000, '1920x1080'),
  mbps12('12 Mbps, 1080p', 12000, '1920x1080'),
  mbps8('8 Mbps, 1080p', 8000, '1920x1080'),
  mbps4('4 Mbps, 720p', 4000, '1280x720'),
  mbps2('2 Mbps, 720p', 2000, '1280x720');

  const StreamQuality(this.title, this.maxBitrate, this.resolution);
  final String title;
  final int? maxBitrate;
  final String resolution;

  static StreamQuality get current =>
      StreamQuality.values.firstWhere((q) => q.name == Prefs.instance.getString(Prefs.quality), orElse: () => original);
}

/// A connected media server.
class PlexServer {
  final String name, machineID, token;
  final Uri baseURL;
  final bool isLocal, owned;
  PlexServer({
    required this.name,
    required this.machineID,
    required this.baseURL,
    required this.token,
    this.isLocal = false,
    this.owned = false,
  });

  Uri url(String path, [List<(String, String)> query = const [], bool includeToken = false]) {
    final items = [...query];
    if (includeToken) items.add(('X-Plex-Token', token));
    var text = baseURL.toString();
    while (text.endsWith('/')) {
      text = text.substring(0, text.length - 1);
    }
    text += path.startsWith('/') ? path : '/$path';
    if (items.isNotEmpty) text += (path.contains('?') ? '&' : '?') + encodeQuery(items);
    return Uri.parse(text);
  }

  Future<PlexContainer> get(String path, [List<(String, String)> query = const []]) async {
    final j = await Http.json(url(path, query), token: token);
    final container = PlexContainer.fromJson(j is Map ? j.cast() : const {});
    container.stamp(machineID, name);
    return container;
  }

  Future<void> send(String path, [List<(String, String)> query = const [], String method = 'GET']) =>
      Http.data(url(path, query), method: method, token: token);

  Future<List<PlexLibrary>> libraries() async => (await get('/library/sections')).directories;

  Future<List<PlexHub>> homeHubs() async => (await get('/hubs', [('count', '16')])).hubs;

  Future<(List<PlexItem>, int)> libraryItems(String section,
      {String sort = 'titleSort', bool unwatchedOnly = false, int start = 0, int size = 60}) async {
    final c = await get('/library/sections/$section/all', [
      ('sort', sort),
      ('X-Plex-Container-Start', '$start'),
      ('X-Plex-Container-Size', '$size'),
      if (unwatchedOnly) ('unwatched', '1'),
    ]);
    return (c.items, c.totalSize ?? c.size ?? c.items.length);
  }

  /// What you've played most in a library.
  Future<List<PlexItem>> mostPlayed(String section) async =>
      (await libraryItems(section, sort: 'viewCount:desc', size: 10)).$1.where((i) => (i.viewCount ?? 0) > 0).toList();

  Future<PlexItem> metadata(String ratingKey) async {
    final items = (await get('/library/metadata/$ratingKey', [('includeMarkers', '1')])).items;
    if (items.isEmpty) throw PlexException('That item is no longer on the server.');
    return items.first;
  }

  Future<List<PlexItem>> children(String ratingKey) async => (await get('/library/metadata/$ratingKey/children')).items;

  Future<List<PlexItem>> allLeaves(String ratingKey) async => (await get('/library/metadata/$ratingKey/allLeaves')).items;

  Future<List<PlexItem>> search(String text) async {
    final hubs = (await get('/hubs/search', [('query', text), ('limit', '30')])).hubs;
    final seen = <String>{};
    return [
      for (final h in hubs)
        for (final i in h.items)
          if (const ['movie', 'show', 'season', 'episode'].contains(i.type) && seen.add(i.ratingKey)) i,
    ];
  }

  /// "More Like This".
  Future<List<PlexItem>> related(String ratingKey) async {
    final c = await get('/library/metadata/$ratingKey/related', [('count', '24')]);
    final seen = <String>{};
    return [
      for (final i in [...c.hubs.expand((h) => h.items), ...c.items])
        if (const ['movie', 'show'].contains(i.type) && i.ratingKey != ratingKey && seen.add(i.ratingKey)) i,
    ];
  }

  Future<List<PlexItem>> extras(String ratingKey) async =>
      (await get('/library/metadata/$ratingKey/extras')).items.where((i) => i.type == 'clip').toList();

  Future<List<PlexItem>> collections(String section) async => (await get('/library/sections/$section/collections')).items;

  Future<List<PlexItem>> playlists() async =>
      (await get('/playlists', [('playlistType', 'video')])).items.where((i) => i.isPlaylist).toList();

  Future<List<PlexItem>> playlistItems(String ratingKey) async => (await get('/playlists/$ratingKey/items')).items;

  Future<List<PlexItem>> items(String path) async => (await get(path)).items;

  Future<List<PlexItem>> itemsWithActor(String section, int actorID) async =>
      (await get('/library/sections/$section/all', [('actor', '$actorID')])).items;

  /// Timeline preview thumbnails, in Roku's BIF format.
  Future<Uint8List> previewThumbnails(int partID) =>
      Http.data(url('/library/parts/$partID/indexes/sd'), token: token, timeout: const Duration(seconds: 60));

  Future<void> setWatched(String ratingKey, bool watched) =>
      send(watched ? '/:/scrobble' : '/:/unscrobble', [('identifier', 'com.plexapp.plugins.library'), ('key', ratingKey)]);

  /// Sets where a video resumes from, without playing it.
  Future<void> setProgress(String ratingKey, double seconds) => send('/:/progress', [
        ('key', ratingKey),
        ('identifier', 'com.plexapp.plugins.library'),
        ('time', '${(seconds * 1000).round()}'),
        ('state', 'stopped'),
      ]);

  /// Saves the audio / subtitle choice on the server. A subtitle ID of 0 turns subtitles off.
  Future<void> selectStreams(int partID, {int? audioID, int? subtitleID}) => send('/library/parts/$partID', [
        ('allParts', '1'),
        if (audioID != null) ('audioStreamID', '$audioID'),
        if (subtitleID != null) ('subtitleStreamID', '$subtitleID'),
      ], 'PUT');

  /// Tells the server where playback is: drives Continue Watching and watched status.
  Future<void> reportTimeline(String ratingKey, String state, int timeMs, int durationMs, String session) async {
    try {
      await Http.data(
        url('/:/timeline', [
          ('ratingKey', ratingKey),
          ('key', '/library/metadata/$ratingKey'),
          ('state', state),
          ('time', '$timeMs'),
          ('duration', '$durationMs'),
          ('playbackTime', '$timeMs'),
          ('hasMDE', '1'),
        ]),
        token: token,
        extraHeaders: {'X-Plex-Session-Identifier': session},
      );
    } catch (_) {}
  }

  Future<void> stopTranscode(String session) async {
    try {
      await send('/video/:/transcode/universal/stop', [('session', session)]);
    } catch (_) {}
  }

  String? imageURL(String? path, int width, int height) {
    if (path == null || path.isEmpty) return null;
    if (path.startsWith('http')) return path;
    return url('/photo/:/transcode', [
      ('width', '$width'),
      ('height', '$height'),
      ('minSize', '1'),
      ('upscale', '1'),
      ('url', path),
    ], true)
        .toString();
  }

  String? directPlayURL(PlexPart part) =>
      (part.key == null || part.key!.isEmpty) ? null : url(part.key!, const [], true).toString();

  /// An HLS stream from Plex's transcoder, for when a lower quality is chosen.
  String transcodeURL(String ratingKey, String session, StreamQuality quality) {
    return url('/video/:/transcode/universal/start.m3u8', [
      ('path', '/library/metadata/$ratingKey'),
      ('mediaIndex', '0'),
      ('partIndex', '0'),
      ('protocol', 'hls'),
      ('fastSeek', '1'),
      ('copyts', '1'),
      ('directPlay', '0'),
      ('directStream', '1'),
      ('directStreamAudio', '1'),
      ('subtitles', 'auto'),
      // Used when the server burns subtitles into the picture.
      ('subtitleSize', '${Prefs.instance.getInt(Prefs.subtitleSize)}'),
      ('audioBoost', '100'),
      ('location', isLocal ? 'lan' : 'wan'),
      ('session', session),
      ('X-Plex-Session-Identifier', session),
      ('X-Plex-Client-Identifier', PlexIdentity.clientIdentifier),
      ('X-Plex-Product', PlexIdentity.product),
      ('X-Plex-Version', PlexIdentity.version),
      ('X-Plex-Platform', 'Chrome'),
      ('X-Plex-Device', PlexIdentity.deviceKind),
      if (quality.maxBitrate != null) ...[
        ('maxVideoBitrate', '${quality.maxBitrate}'),
        ('videoBitrate', '${quality.maxBitrate}'),
        ('videoResolution', quality.resolution),
        ('videoQuality', '100'),
      ],
      ('X-Plex-Token', token),
    ]).toString();
  }

  Map<String, String> streamHeaders(String session) {
    final h = {...PlexIdentity.headers};
    h.remove('Accept');
    h['X-Plex-Token'] = token;
    h['X-Plex-Session-Identifier'] = session;
    return h;
  }
}

/// Picks the best address for a server.
class PlexConnector {
  static Future<PlexServer> connect(PlexResource resource, String userToken, {String? preferredURI}) async {
    final token = resource.accessToken ?? userToken;
    var candidates = resource.connections.where((c) => !c.ipv6 && c.uri.isNotEmpty).toList();
    if (candidates.isEmpty) candidates = resource.connections.where((c) => c.uri.isNotEmpty).toList();
    if (candidates.isEmpty) throw PlexException('${resource.name} didn\'t publish any addresses to connect to.');

    PlexServer make(PlexConnection c) => PlexServer(
          name: resource.name,
          machineID: resource.clientIdentifier,
          baseURL: Uri.parse(c.uri),
          token: token,
          isLocal: c.local && !c.relay,
          owned: resource.owned,
        );

    // The address that worked last time is usually still right.
    if (preferredURI != null) {
      final last = candidates.where((c) => c.uri == preferredURI).firstOrNull;
      if (last != null && await _reachable(last.uri, token, const Duration(seconds: 4))) return make(last);
    }

    // Try every address at once; a local one wins immediately, others wait for the rest.
    final done = Completer<PlexConnection?>();
    PlexConnection? best;
    var pending = candidates.length;
    for (final c in candidates) {
      _reachable(c.uri, token, const Duration(seconds: 8)).then((ok) {
        pending--;
        if (ok && (best == null || c.rank < best!.rank)) best = c;
        if (!done.isCompleted && ((best != null && best!.rank <= 1) || pending == 0)) done.complete(best);
      });
    }
    final winner = await done.future;
    if (winner == null) {
      throw PlexException('None of ${resource.name}\'s addresses answered. Check that the server is running and reachable.');
    }
    return make(winner);
  }

  static Future<bool> _reachable(String uri, String token, Duration timeout) async {
    try {
      await Http.data(Uri.parse('$uri/identity'), token: token, timeout: timeout);
      return true;
    } catch (_) {
      return false;
    }
  }
}
