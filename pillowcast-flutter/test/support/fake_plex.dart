import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'sample_media.dart';

/// A stand-in for plex.tv and one Plex Media Server, so tests can sign in, browse and play
/// without a Plex account. It serves both from one local port.
///
/// Library:
///   Movies (section 1): "Moonlight Drive" (100), "The Quiet Harbor" (101)
///   TV Shows (section 2): "Sleepy Hollow Lane" (200), season 1 (201), episodes 211–213
///   Playlist "Wind Down" (300)
/// Every video is the same 40-second clip. Episode 211 has an intro at 2–8 s and credits from 34 s.
class FakePlex {
  FakePlex._(this._server);

  final HttpServer _server;
  static const machineID = 'fake-server-1';
  static const serverName = 'Bedroom Server';
  static const accountToken = 'account-token';
  static const kidsToken = 'kids-token';

  /// The PIN is approved on this many checks (sign-in polls every 2 s).
  int approveOnCheck = 1;
  int _pinChecks = 0;

  /// Every request, as "METHOD /path?query".
  final requests = <String>[];
  final timelines = <Map<String, String>>[];
  final scrobbled = <String>[];
  final unscrobbled = <String>[];

  /// Watched state, by ratingKey.
  final watched = <String>{};
  /// Resume points (ms), by ratingKey.
  final offsets = <String, int>{'212': 12000};

  /// The server's own settings, by id.
  final prefs = <String, String>{'FriendlyName': serverName, 'allowMediaDeletion': 'true', 'ScannerLowPriority': 'false', 'TranscoderQuality': '0'};
  /// Titles and summaries changed by editing, by ratingKey.
  final edits = <String, Map<String, String>>{};
  final deleted = <String>{};
  /// The server can't be reached, as just after waking up.
  bool offline = false;

  String get base => 'http://127.0.0.1:${_server.port}';

  static Future<FakePlex> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakePlex._(server);
    server.listen(fake._handle);
    return fake;
  }

  Future<void> close() => _server.close(force: true);

  int count(String prefix) => requests.where((r) => r.contains(prefix)).length;

  // ---------------------------------------------------------------- data

  Map<String, dynamic> _part(String rk) => {
        'id': int.parse(rk) * 10,
        'key': '/library/parts/${int.parse(rk) * 10}/file.mp4',
        'file': '/media/$rk.mp4',
        'container': 'mp4',
        'duration': 40000,
        'Stream': [
          {'id': 1, 'streamType': 1, 'codec': 'h264', 'displayTitle': '160p (H.264)'},
          {'id': 2, 'streamType': 2, 'codec': 'aac', 'displayTitle': 'English (AAC Mono)', 'language': 'English', 'selected': true},
        ],
      };

  Map<String, dynamic> _media(String rk) => {
        'duration': 40000,
        'container': 'mp4',
        'videoCodec': 'h264',
        'audioCodec': 'aac',
        'videoResolution': 'sd',
        'Part': [_part(rk)],
      };

  Map<String, dynamic> _movie(String rk, String title, int year, String summary) => {
        'ratingKey': rk,
        'key': '/library/metadata/$rk',
        'type': 'movie',
        'title': title,
        'year': year,
        'summary': summary,
        'thumb': '/library/metadata/$rk/thumb/1',
        'art': '/library/metadata/$rk/art/1',
        'duration': 40000,
        'contentRating': 'PG',
        'librarySectionID': 1,
        'Genre': [
          {'tag': 'Drama'},
        ],
        'Role': [
          {'id': 501, 'tag': 'Ada Lune', 'role': 'The Driver'},
        ],
        'Director': [
          {'tag': 'Sam Night'},
        ],
        if (watched.contains(rk)) 'viewCount': 1,
        if (offsets[rk] != null) 'viewOffset': offsets[rk],
        'Media': [_media(rk)],
      };

  Map<String, dynamic> get _show => {
        'ratingKey': '200',
        'key': '/library/metadata/200/children',
        'type': 'show',
        'title': 'Sleepy Hollow Lane',
        'year': 2024,
        'summary': 'A gentle show about a very quiet street.',
        'thumb': '/library/metadata/200/thumb/1',
        'art': '/library/metadata/200/art/1',
        'leafCount': 3,
        'viewedLeafCount': ['211', '212', '213'].where(watched.contains).length,
        'childCount': 1,
        'librarySectionID': 2,
      };

  Map<String, dynamic> get _season => {
        'ratingKey': '201',
        'key': '/library/metadata/201/children',
        'parentRatingKey': '200',
        'type': 'season',
        'title': 'Season 1',
        'parentTitle': 'Sleepy Hollow Lane',
        'index': 1,
        'thumb': '/library/metadata/201/thumb/1',
        'leafCount': 3,
        'viewedLeafCount': ['211', '212', '213'].where(watched.contains).length,
      };

  Map<String, dynamic> _episode(int n, {bool markers = false}) {
    final rk = '${210 + n}';
    return {
      'ratingKey': rk,
      'key': '/library/metadata/$rk',
      'parentRatingKey': '201',
      'grandparentRatingKey': '200',
      'type': 'episode',
      'title': const ['', 'The Porch Light', 'Crickets', 'Last Bus Home'][n],
      'grandparentTitle': 'Sleepy Hollow Lane',
      'parentTitle': 'Season 1',
      'index': n,
      'parentIndex': 1,
      'librarySectionID': 2,
      'summary': 'Episode $n.',
      'thumb': '/library/metadata/$rk/thumb/1',
      'grandparentThumb': '/library/metadata/200/thumb/1',
      'grandparentArt': '/library/metadata/200/art/1',
      'duration': 40000,
      if (watched.contains(rk)) 'viewCount': 1,
      if (offsets[rk] != null) 'viewOffset': offsets[rk],
      if (markers)
        'Marker': [
          {'id': 1, 'type': 'intro', 'startTimeOffset': 2000, 'endTimeOffset': 8000},
          {'id': 2, 'type': 'credits', 'startTimeOffset': 34000, 'endTimeOffset': 40000, 'final': true},
        ],
      'Media': [_media(rk)],
    };
  }

  List<Map<String, dynamic>> get _movies => [
        _movie('100', 'Moonlight Drive', 2021, 'A slow drive through a sleeping city.'),
        _movie('101', 'The Quiet Harbor', 2019, 'Boats, fog and not much else.'),
      ];

  List<Map<String, dynamic>> get _episodes => [_episode(1, markers: true), _episode(2), _episode(3)];

  Map<String, dynamic>? _metadata(String rk) => switch (rk) {
        '100' || '101' => _movies.firstWhere((m) => m['ratingKey'] == rk),
        '200' => _show,
        '201' => _season,
        '211' => _episode(1, markers: true),
        '212' => _episode(2),
        '213' => _episode(3),
        '300' => _playlist,
        _ => null,
      };

  Map<String, dynamic> get _playlist => {
        'ratingKey': '300',
        'key': '/playlists/300/items',
        'type': 'playlist',
        'title': 'Wind Down',
        'playlistType': 'video',
        'leafCount': 2,
        'composite': '/playlists/300/composite/1',
      };

  // ---------------------------------------------------------------- serving

  Map<String, dynamic> _container(Map<String, dynamic> body) => {'MediaContainer': body};

  Map<String, dynamic> _items(List<Map<String, dynamic>> all) {
    final items = [
      for (final m in all)
        if (!deleted.contains(m['ratingKey'])) {...m, ...?edits[m['ratingKey']]},
    ];
    return _container({'size': items.length, 'totalSize': items.length, 'Metadata': items});
  }

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    final q = req.uri.queryParameters;
    requests.add('${req.method} ${req.uri}');
    final res = req.response;
    try {
      // The app sends tokens as a header; mpv sends them in the URL.
      final token = req.headers.value('X-Plex-Token') ?? q['X-Plex-Token'];

      Future<void> json(Object body, [int status = 200]) async {
        res.statusCode = status;
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode(body));
        await res.close();
      }

      Future<void> empty([int status = 200]) async {
        res.statusCode = status;
        await res.close();
      }

      // ---- plex.tv
      if (path == '/api/v2/pins' && req.method == 'POST') {
        _pinChecks = 0;
        return await json({'id': 4242, 'code': q['strong'] == 'true' ? 'longstrongcode' : 'ZZZZ'}, 201);
      }
      if (path == '/api/v2/pins/4242') {
        _pinChecks++;
        return await json({'id': 4242, 'code': 'ZZZZ', 'authToken': _pinChecks >= approveOnCheck ? accountToken : null});
      }
      if (path == '/auth') return await empty();
      if (path.startsWith('/api/')) {
        if (token != accountToken && token != kidsToken) return await empty(401);
        if (path == '/api/v2/user') {
          return await json({'username': 'sleeper', 'title': token == kidsToken ? 'Kids' : 'Test Sleeper', 'uuid': 'u-1'});
        }
        if (path == '/api/v2/resources') {
          return await json([
            {
              'name': serverName,
              'provides': 'server',
              'clientIdentifier': machineID,
              'accessToken': token,
              'owned': true,
              'presence': true,
              'connections': [
                {'uri': base, 'protocol': 'http', 'local': true, 'relay': false, 'IPv6': false},
              ],
            },
            {'name': 'Living Room TV', 'provides': 'player', 'clientIdentifier': 'tv-1', 'connections': []},
          ]);
        }
        if (path == '/api/v2/home/users') {
          return await json({
            'users': [
              {'id': 1, 'uuid': 'u-1', 'title': 'Test Sleeper', 'admin': true, 'protected': false},
              {'id': 2, 'uuid': 'u-kids', 'title': 'Kids', 'admin': false, 'protected': true},
            ],
          });
        }
        if (path == '/api/v2/home/users/u-kids/switch' && req.method == 'POST') {
          if (q['pin'] != '1234') return await empty(403);
          return await json({'authToken': kidsToken});
        }
        if (path == '/api/v2/home/users/u-1/switch' && req.method == 'POST') return await json({'authToken': accountToken});
        return await empty(404);
      }

      // ---- the media server
      if (token != accountToken && token != kidsToken) return await empty(401);

      if (offline && (path == '/identity' || path.startsWith('/library/'))) return await empty(503);
      if (path == '/identity') return await json(_container({'machineIdentifier': machineID}));
      if (path == '/library/sections') {
        return await json(_container({
          'size': 3,
          'Directory': [
            {'key': '1', 'title': 'Movies', 'type': 'movie'},
            {'key': '2', 'title': 'TV Shows', 'type': 'show'},
            {'key': '3', 'title': 'Music', 'type': 'artist'},
          ],
        }));
      }
      if (path == '/hubs') {
        final continuing = [for (final rk in offsets.keys) ?_metadata(rk)];
        return await json(_container({
          'size': 2,
          'Hub': [
            {'title': 'Continue Watching', 'hubIdentifier': 'home.continue', 'size': continuing.length, 'Metadata': continuing},
            {'title': 'Recently Added Movies', 'hubIdentifier': 'home.movies.recent', 'size': 2, 'Metadata': _movies},
            {'title': 'Recently Added TV', 'hubIdentifier': 'home.television.recent', 'size': 1, 'Metadata': [_show]},
          ],
        }));
      }
      if (req.method == 'PUT' && RegExp(r'^/library/sections/\d+/all$').hasMatch(path)) {
        edits[q['id']!] = {'title': q['title.value']!, 'summary': q['summary.value']!};
        return await empty();
      }
      if (req.uri.queryParameters['sort'] == 'viewCount:desc') {
        final all = path == '/library/sections/2/all' ? [_show] : _movies;
        return await json(_items([for (final (i, m) in all.indexed) {...m, 'viewCount': 9 - i}]));
      }
      if (path == '/library/sections/1/all') {
        final actor = q['actor'];
        return await json(_items(actor == null || actor == '501' ? _movies : []));
      }
      if (path == '/library/sections/2/all') return await json(_items([_show]));
      if (path.endsWith('/collections')) return await json(_items([]));
      if (path == '/hubs/search') {
        final text = (q['query'] ?? '').toLowerCase();
        final all = [..._movies, _show, ..._episodes];
        final hits = all.where((m) => (m['title'] as String).toLowerCase().contains(text)).toList();
        return await json(_container({
          'Hub': [
            {'title': 'Results', 'hubIdentifier': 'search', 'type': 'mixed', 'Metadata': hits},
          ],
        }));
      }
      if (path == '/playlists') return await json(_items([_playlist]));
      if (path == '/playlists/300/items') return await json(_items([_movies.first, _episode(3)]));

      // ---- managing the server
      if (path == '/:/prefs') {
        if (req.method == 'PUT') {
          for (final MapEntry(:key, :value) in q.entries) {
            if (prefs.containsKey(key)) prefs[key] = value;
          }
          return await empty();
        }
        Map<String, dynamic> setting(String id, String label, String type, String group, {bool advanced = false, bool hidden = false, String? choices}) => {
              'id': id,
              'label': label,
              'summary': 'About $label.',
              'type': type,
              'group': group,
              'advanced': advanced,
              'hidden': hidden,
              // Plex sends real booleans and numbers.
              'value': switch (type) { 'bool' => prefs[id] == 'true', 'int' => int.parse(prefs[id] ?? '0'), _ => prefs[id] ?? '' },
              'enumValues': ?choices,
            };
        return await json(_container({
          'size': 5,
          'Setting': [
            setting('FriendlyName', 'Friendly name', 'text', 'general'),
            setting('allowMediaDeletion', 'Allow media deletion', 'bool', 'library'),
            setting('ScannerLowPriority', 'Run scanner tasks at a lower priority', 'bool', 'library', advanced: true),
            setting('TranscoderQuality', 'Transcoder quality', 'int', 'transcoder', choices: '0:Automatic|1:Prefer higher speed|2:Prefer higher quality'),
            setting('SecretThing', 'Not for people', 'text', '', hidden: true),
          ],
        }));
      }
      if (path == '/status/sessions') {
        return await json(_container({
          'size': 1,
          'Metadata': [
            {
              'sessionKey': '7',
              'title': 'Crickets',
              'grandparentTitle': 'Sleepy Hollow Lane',
              'User': {'title': 'Robin'},
              'Player': {'title': 'Bedroom TV', 'state': 'paused'},
              'Session': {'id': 'abc'},
            },
          ],
        }));
      }
      if (path == '/status/sessions/terminate') return await empty();
      if (RegExp(r'^/library/sections/\d+/(refresh|emptyTrash)$').hasMatch(path)) return await empty();
      if (req.method == 'PUT' && RegExp(r'^/library/metadata/\d+/(refresh|analyze)$').hasMatch(path)) return await empty();
      final removing = RegExp(r'^/(?:library/metadata|playlists)/(\d+)$').firstMatch(path);
      if (removing != null && req.method == 'DELETE') {
        if (prefs['allowMediaDeletion'] != 'true') return await empty(403);
        deleted.add(removing.group(1)!);
        return await empty();
      }
      if (removing != null && req.method == 'PUT') {
        edits[removing.group(1)!] = {'title': q['title'] ?? '', 'summary': q['summary'] ?? ''};
        return await empty();
      }

      final meta = RegExp(r'^/library/metadata/(\d+)(/[a-zA-Z]+)?(/.*)?$').firstMatch(path);
      if (meta != null) {
        final rk = meta.group(1)!;
        final sub = meta.group(2);
        if (sub == '/thumb' || sub == '/art' || sub == '/composite') return await _image(res, path);
        if (sub == '/children') {
          if (rk == '200') return await json(_items([_season]));
          if (rk == '201') return await json(_items(_episodes));
          return await json(_items([]));
        }
        if (sub == '/allLeaves') return await json(_items(rk == '200' || rk == '201' ? _episodes : []));
        if (sub == '/related' || sub == '/extras') return await json(_container({'size': 0}));
        final m = deleted.contains(rk) ? null : _metadata(rk);
        if (m == null) return await empty(404);
        return await json(_items([m]));
      }
      if (path == '/playlists/300/composite/1') return await _image(res, path);
      if (path == '/photo/:/transcode') return await _image(res, q['url'] ?? '');

      if (path == '/:/timeline') {
        timelines.add(q);
        final rk = q['ratingKey'];
        final time = int.tryParse(q['time'] ?? '');
        if (rk != null && time != null) offsets[rk] = time;
        return await empty();
      }
      if (path == '/:/scrobble') {
        scrobbled.add(q['key'] ?? '');
        watched.add(q['key'] ?? '');
        offsets.remove(q['key']);
        return await empty();
      }
      if (path == '/:/unscrobble') {
        unscrobbled.add(q['key'] ?? '');
        watched.remove(q['key']);
        return await empty();
      }
      if (path == '/:/progress') return await empty();
      if (RegExp(r'^/library/parts/\d+$').hasMatch(path)) return await empty(); // stream selection
      if (RegExp(r'^/library/parts/\d+/indexes/sd$').hasMatch(path)) return await empty(404);
      if (RegExp(r'^/library/parts/\d+/file\.mp4$').hasMatch(path)) return await _video(req);
      if (path.startsWith('/video/:/transcode/universal/stop')) return await empty();
      return await empty(404);
    } catch (e) {
      try {
        res.statusCode = 500;
        res.write('$e');
        await res.close();
      } catch (_) {}
    }
  }

  /// Optional cover art, for README screenshots: `PILLOWCAST_FAKE_ART=<dir>` holding
  /// `<ratingKey>-thumb.jpg` and `<ratingKey>-art.jpg`. Tests use a plain placeholder.
  static final _artDir = Platform.environment['PILLOWCAST_FAKE_ART'];

  Future<void> _image(HttpResponse res, String path) async {
    final m = RegExp(r'/(?:library/metadata|playlists)/(\d+)/(thumb|art|composite)').firstMatch(path);
    final dir = _artDir;
    if (dir != null && m != null) {
      final rk = m.group(1)!;
      final kind = m.group(2) == 'art' ? 'art' : 'thumb';
      final file = [File('$dir/$rk-$kind.jpg'), File('$dir/$rk-thumb.jpg')].where((f) => f.existsSync()).firstOrNull;
      if (file != null) {
        res.headers.contentType = ContentType('image', 'jpeg');
        res.add(file.readAsBytesSync());
        return res.close();
      }
    }
    res.headers.contentType = ContentType('image', 'png');
    res.add(samplePoster);
    await res.close();
  }

  /// Serves the clip with byte ranges, like a real server: mpv seeks with them.
  Future<void> _video(HttpRequest req) async {
    final res = req.response;
    final custom = Platform.environment['PILLOWCAST_FAKE_VIDEO'];
    final Uint8List data = custom != null && File(custom).existsSync() ? File(custom).readAsBytesSync() : sampleVideo;
    res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    res.headers.contentType = ContentType('video', 'mp4');
    final range = req.headers.value(HttpHeaders.rangeHeader);
    final match = range == null ? null : RegExp(r'bytes=(\d*)-(\d*)').firstMatch(range);
    if (match != null) {
      var start = int.tryParse(match.group(1)!) ?? 0;
      var end = int.tryParse(match.group(2)!) ?? data.length - 1;
      if (match.group(1)!.isEmpty) {
        start = data.length - end;
        end = data.length - 1;
      }
      if (start >= data.length) {
        res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */${data.length}');
        return res.close();
      }
      end = end.clamp(start, data.length - 1);
      res.statusCode = HttpStatus.partialContent;
      res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/${data.length}');
      res.contentLength = end - start + 1;
      if (req.method != 'HEAD') res.add(data.sublist(start, end + 1));
    } else {
      res.contentLength = data.length;
      if (req.method != 'HEAD') res.add(data);
    }
    await res.close();
  }
}
