// Plex data, as the server and plex.tv send it (JSON). Mirrors the Mac app's models.

String? _str(Object? v) {
  if (v == null) return null;
  if (v is String) return v;
  return v.toString();
}

int? _int(Object? v) {
  if (v is int) return v;
  if (v is double) return v.round();
  if (v is String) return int.tryParse(v);
  if (v is bool) return v ? 1 : 0;
  return null;
}

double? _double(Object? v) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v);
  return null;
}

bool? _bool(Object? v) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) return v == '1' || v.toLowerCase() == 'true';
  return null;
}

List<Map<String, dynamic>> _list(Object? v) {
  if (v is List) return v.whereType<Map>().map((m) => m.cast<String, dynamic>()).toList();
  if (v is Map) return [v.cast<String, dynamic>()];
  return const [];
}

class PlexPin {
  final int id;
  final String code;
  final String? authToken;
  PlexPin(this.id, this.code, this.authToken);
  factory PlexPin.fromJson(Map<String, dynamic> j) =>
      PlexPin(_int(j['id']) ?? 0, _str(j['code']) ?? '', _str(j['authToken']));
}

class PlexUser {
  final String? username, title, thumb, uuid;
  PlexUser({this.username, this.title, this.thumb, this.uuid});
  factory PlexUser.fromJson(Map<String, dynamic> j) => PlexUser(
        username: _str(j['username']),
        title: _str(j['title']),
        thumb: _str(j['thumb']),
        uuid: _str(j['uuid']),
      );
  String get displayName => title ?? username ?? 'Plex user';
}

/// A profile in the account's Plex Home.
class PlexHomeUser {
  final int id;
  final String uuid, title;
  final String? thumb;
  final bool isAdmin, isProtected;
  PlexHomeUser({
    required this.id,
    required this.uuid,
    required this.title,
    this.thumb,
    this.isAdmin = false,
    this.isProtected = false,
  });
  factory PlexHomeUser.fromJson(Map<String, dynamic> j) => PlexHomeUser(
        id: _int(j['id']) ?? 0,
        uuid: _str(j['uuid']) ?? '',
        title: _str(j['title']) ?? _str(j['friendlyName']) ?? _str(j['username']) ?? 'Profile',
        thumb: _str(j['thumb']),
        isAdmin: _bool(j['admin']) ?? false,
        isProtected: _bool(j['protected']) ?? false,
      );
}

class PlexConnection {
  final String uri, protocol;
  final bool local, relay, ipv6;
  PlexConnection({required this.uri, this.protocol = '', this.local = false, this.relay = false, this.ipv6 = false});
  factory PlexConnection.fromJson(Map<String, dynamic> j) => PlexConnection(
        uri: _str(j['uri']) ?? '',
        protocol: _str(j['protocol']) ?? '',
        local: _bool(j['local']) ?? false,
        relay: _bool(j['relay']) ?? false,
        ipv6: _bool(j['IPv6']) ?? false,
      );

  /// Lower is better: local HTTPS, local HTTP, remote, then Plex's slow relay.
  int get rank {
    if (relay) return 3;
    if (local) return protocol == 'https' ? 0 : 1;
    return 2;
  }
}

class PlexResource {
  final String name, provides, clientIdentifier;
  final String? accessToken;
  final bool owned, presence;
  final List<PlexConnection> connections;
  PlexResource({
    required this.name,
    required this.provides,
    required this.clientIdentifier,
    this.accessToken,
    this.owned = false,
    this.presence = true,
    this.connections = const [],
  });
  factory PlexResource.fromJson(Map<String, dynamic> j) => PlexResource(
        name: _str(j['name']) ?? 'Plex Server',
        provides: _str(j['provides']) ?? '',
        clientIdentifier: _str(j['clientIdentifier']) ?? '',
        accessToken: _str(j['accessToken']),
        owned: _bool(j['owned']) ?? false,
        presence: _bool(j['presence']) ?? true,
        connections: _list(j['connections']).map(PlexConnection.fromJson).toList(),
      );
  bool get isServer => provides.split(',').contains('server');
}

class PlexLibrary {
  final String key, title, type;
  String serverID;
  PlexLibrary({required this.key, required this.title, required this.type, this.serverID = ''});
  factory PlexLibrary.fromJson(Map<String, dynamic> j) =>
      PlexLibrary(key: _str(j['key']) ?? '', title: _str(j['title']) ?? 'Library', type: _str(j['type']) ?? '');
  String get id => '$serverID/$key';
  bool get isVideo => type == 'movie' || type == 'show';
}

class PlexStream {
  final int id, streamType;
  final int? index;
  final String? codec, displayTitle, extendedDisplayTitle, title, language, languageCode, key;
  final bool selected, isDefault, forced;
  PlexStream({
    required this.id,
    required this.streamType,
    this.index,
    this.codec,
    this.displayTitle,
    this.extendedDisplayTitle,
    this.title,
    this.language,
    this.languageCode,
    this.key,
    this.selected = false,
    this.isDefault = false,
    this.forced = false,
  });
  factory PlexStream.fromJson(Map<String, dynamic> j) => PlexStream(
        id: _int(j['id']) ?? 0,
        streamType: _int(j['streamType']) ?? 0,
        index: _int(j['index']),
        codec: _str(j['codec']),
        displayTitle: _str(j['displayTitle']),
        extendedDisplayTitle: _str(j['extendedDisplayTitle']),
        title: _str(j['title']),
        language: _str(j['language']),
        languageCode: _str(j['languageCode']),
        key: _str(j['key']),
        selected: _bool(j['selected']) ?? false,
        isDefault: _bool(j['default']) ?? false,
        forced: _bool(j['forced']) ?? false,
      );
  String get label => extendedDisplayTitle ?? displayTitle ?? title ?? language ?? 'Track $id';
  bool get isAudio => streamType == 2;
  bool get isSubtitle => streamType == 3;
  /// A subtitle file next to the video, rather than inside it.
  bool get isExternal => key != null && key!.isNotEmpty;
}

class PlexPart {
  final int id;
  final String? key, container, indexes;
  /// Where the file is on the server. Only the server's owner is told.
  final String? file;
  final int? duration;
  final List<PlexStream> streams;
  PlexPart({required this.id, this.key, this.file, this.container, this.indexes, this.duration, this.streams = const []});
  factory PlexPart.fromJson(Map<String, dynamic> j) => PlexPart(
        id: _int(j['id']) ?? 0,
        key: _str(j['key']),
        file: _str(j['file']),
        container: _str(j['container']),
        indexes: _str(j['indexes']),
        duration: _int(j['duration']),
        streams: _list(j['Stream']).map(PlexStream.fromJson).toList(),
      );
  bool get hasPreviewThumbnails => indexes?.contains('sd') ?? false;
  List<PlexStream> get audioStreams => streams.where((s) => s.isAudio).toList();
  List<PlexStream> get subtitleStreams => streams.where((s) => s.isSubtitle).toList();
}

class PlexMedia {
  final int? duration;
  final String? container, videoCodec, audioCodec, videoResolution;
  final List<PlexPart> parts;
  PlexMedia({this.duration, this.container, this.videoCodec, this.audioCodec, this.videoResolution, this.parts = const []});
  factory PlexMedia.fromJson(Map<String, dynamic> j) => PlexMedia(
        duration: _int(j['duration']),
        container: _str(j['container']),
        videoCodec: _str(j['videoCodec']),
        audioCodec: _str(j['audioCodec']),
        videoResolution: _str(j['videoResolution']),
        parts: _list(j['Part']).map(PlexPart.fromJson).toList(),
      );
}

/// Where Plex detected an intro or the credits (needs Plex Pass on the server).
class PlexMarker {
  final int id;
  final String type;
  /// Seconds.
  final double start, end;
  final bool isFinal;
  PlexMarker({required this.id, required this.type, required this.start, required this.end, this.isFinal = false});
  factory PlexMarker.fromJson(Map<String, dynamic> j) {
    final start = (_int(j['startTimeOffset']) ?? 0) / 1000;
    return PlexMarker(
      id: _int(j['id']) ?? (start * 1000).round(),
      type: _str(j['type']) ?? '',
      start: start,
      end: (_int(j['endTimeOffset']) ?? 0) / 1000,
      isFinal: _bool(j['final']) ?? false,
    );
  }
  bool get isIntro => type == 'intro';
  bool get isCredits => type == 'credits';
}

/// An actor and the character they play.
class PlexRole {
  final int? tagID;
  final String name;
  final String? character, thumb;
  PlexRole({this.tagID, required this.name, this.character, this.thumb});
  factory PlexRole.fromJson(Map<String, dynamic> j) =>
      PlexRole(tagID: _int(j['id']), name: _str(j['tag']) ?? '', character: _str(j['role']), thumb: _str(j['thumb']));
}

/// One movie, show, season, episode, collection, playlist or extra ("Metadata" in Plex's API).
class PlexItem {
  final String ratingKey, key, type, title;
  final String? summary, thumb, art, parentThumb, grandparentThumb, grandparentArt;
  final String? parentTitle, grandparentTitle, parentRatingKey, grandparentRatingKey;
  final String? contentRating, originallyAvailableAt, subtype, composite, tagline, studio;
  final int? year, index, parentIndex, duration, viewOffset, viewCount, leafCount, viewedLeafCount;
  final int? childCount, extraType, addedAt, lastViewedAt, librarySectionID;
  final double? audienceRating, rating;
  final List<String> genres, directors, writers;
  final List<PlexRole> roles;
  final List<PlexMedia> media;
  final List<PlexMarker> markers;
  /// The server this item lives on (its machine identifier).
  String serverID;

  PlexItem({
    required this.ratingKey,
    this.key = '',
    required this.type,
    required this.title,
    this.summary,
    this.thumb,
    this.art,
    this.parentThumb,
    this.grandparentThumb,
    this.grandparentArt,
    this.parentTitle,
    this.grandparentTitle,
    this.parentRatingKey,
    this.grandparentRatingKey,
    this.contentRating,
    this.originallyAvailableAt,
    this.subtype,
    this.composite,
    this.tagline,
    this.studio,
    this.year,
    this.index,
    this.parentIndex,
    this.duration,
    this.viewOffset,
    this.viewCount,
    this.leafCount,
    this.viewedLeafCount,
    this.childCount,
    this.extraType,
    this.addedAt,
    this.lastViewedAt,
    this.librarySectionID,
    this.audienceRating,
    this.rating,
    this.genres = const [],
    this.directors = const [],
    this.writers = const [],
    this.roles = const [],
    this.media = const [],
    this.markers = const [],
    this.serverID = '',
  });

  factory PlexItem.fromJson(Map<String, dynamic> j) {
    List<String> tags(String k) => _list(j[k]).map((t) => _str(t['tag']) ?? '').where((t) => t.isNotEmpty).toList();
    final markers = _list(j['Marker'])
        .map(PlexMarker.fromJson)
        .where((m) => (m.isIntro || m.isCredits) && m.end > m.start)
        .toList()
      ..sort((a, b) => a.start.compareTo(b.start));
    return PlexItem(
      ratingKey: _str(j['ratingKey']) ?? '',
      key: _str(j['key']) ?? '',
      type: _str(j['type']) ?? '',
      title: _str(j['title']) ?? '',
      summary: _str(j['summary']),
      thumb: _str(j['thumb']),
      art: _str(j['art']),
      parentThumb: _str(j['parentThumb']),
      grandparentThumb: _str(j['grandparentThumb']),
      grandparentArt: _str(j['grandparentArt']),
      parentTitle: _str(j['parentTitle']),
      grandparentTitle: _str(j['grandparentTitle']),
      parentRatingKey: _str(j['parentRatingKey']),
      grandparentRatingKey: _str(j['grandparentRatingKey']),
      contentRating: _str(j['contentRating']),
      originallyAvailableAt: _str(j['originallyAvailableAt']),
      subtype: _str(j['subtype']),
      composite: _str(j['composite']),
      tagline: _str(j['tagline']),
      studio: _str(j['studio']),
      year: _int(j['year']),
      index: _int(j['index']),
      parentIndex: _int(j['parentIndex']),
      duration: _int(j['duration']),
      viewOffset: _int(j['viewOffset']),
      viewCount: _int(j['viewCount']),
      leafCount: _int(j['leafCount']),
      viewedLeafCount: _int(j['viewedLeafCount']),
      childCount: _int(j['childCount']),
      extraType: _int(j['extraType']),
      addedAt: _int(j['addedAt']),
      lastViewedAt: _int(j['lastViewedAt']),
      librarySectionID: _int(j['librarySectionID']),
      audienceRating: _double(j['audienceRating']),
      rating: _double(j['rating']),
      genres: tags('Genre'),
      directors: tags('Director'),
      writers: tags('Writer'),
      roles: _list(j['Role']).map(PlexRole.fromJson).where((r) => r.name.isNotEmpty).toList(),
      media: _list(j['Media']).map(PlexMedia.fromJson).toList(),
      markers: markers,
    );
  }

  /// Unique across servers: two servers can use the same ratingKey.
  String get id => '$serverID/$ratingKey';

  bool get isPlayable => const ['movie', 'episode', 'clip'].contains(type);
  bool get isContainer => type == 'show' || type == 'season';
  bool get isCollection => type == 'collection';
  bool get isPlaylist => type == 'playlist';
  bool get isTrailer => subtype == 'trailer' || extraType == 1;
  PlexPart? get part => media.isEmpty || media.first.parts.isEmpty ? null : media.first.parts.first;

  bool get isWatched {
    if (isContainer) return (leafCount ?? 0) > 0 && viewedLeafCount == leafCount;
    return (viewCount ?? 0) > 0;
  }

  int? get unwatchedCount {
    if (!isContainer || leafCount == null) return null;
    final left = leafCount! - (viewedLeafCount ?? 0);
    return left > 0 ? left : null;
  }

  /// Fraction watched, for items that were started but not finished.
  double? get progress {
    final offset = viewOffset, total = duration;
    if (offset == null || offset <= 0 || total == null || total <= 0) return null;
    return (offset / total).clamp(0, 1).toDouble();
  }

  String? get episodeCode => type == 'episode' ? 'S${parentIndex ?? 0} · E${index ?? 0}' : null;

  String? get posterPath => switch (type) {
        'episode' => grandparentThumb ?? parentThumb ?? thumb,
        'season' => thumb ?? parentThumb,
        'playlist' => composite ?? thumb,
        _ => thumb,
      };

  String? get landscapePath => type == 'episode' ? (thumb ?? art ?? grandparentArt) : (art ?? thumb);
  String? get backdropPath => art ?? grandparentArt;

  String get cardTitle => switch (type) {
        'episode' => grandparentTitle ?? title,
        'season' => parentTitle ?? title,
        _ => title,
      };

  String get cardSubtitle {
    String plural(int n, String word) => '$n $word${n == 1 ? '' : 's'}';
    return switch (type) {
      'episode' => [episodeCode, title].whereType<String>().join(' — '),
      'season' => title,
      'show' => leafCount != null ? plural(leafCount!, 'episode') : (year?.toString() ?? ''),
      'collection' => childCount != null ? plural(childCount!, 'item') : '',
      'playlist' => leafCount != null ? plural(leafCount!, 'item') : '',
      'clip' => extraLabel,
      _ => year?.toString() ?? '',
    };
  }

  String get extraLabel {
    switch (subtype ?? '') {
      case 'trailer':
        return 'Trailer';
      case 'behindTheScenes':
        return 'Behind the Scenes';
      case 'deletedScene':
        return 'Deleted Scene';
      case 'featurette':
        return 'Featurette';
      case 'interview':
        return 'Interview';
      case 'sceneOrSample':
      case 'scene':
        return 'Scene';
      case 'short':
        return 'Short';
    }
    return switch (extraType ?? 0) {
      1 => 'Trailer',
      2 => 'Deleted Scene',
      3 => 'Interview',
      5 => 'Behind the Scenes',
      6 => 'Scene',
      9 => 'Featurette',
      10 => 'Short',
      _ => 'Extra',
    };
  }

  String? get durationText => duration == null ? null : formatDuration(duration!);

  String? get remainingText {
    final offset = viewOffset, total = duration;
    if (offset == null || total == null || offset <= 0 || total <= offset) return null;
    return '${formatDuration(total - offset)} left';
  }

  PlexItem copyWith({int? viewOffset, int? viewCount, int? viewedLeafCount}) {
    final j = toJsonLite();
    if (viewOffset != null) j['viewOffset'] = viewOffset;
    if (viewCount != null) j['viewCount'] = viewCount;
    if (viewedLeafCount != null) j['viewedLeafCount'] = viewedLeafCount;
    return PlexItem.fromJson(j)..serverID = serverID;
  }

  /// Enough to rebuild a card (not media or markers).
  Map<String, dynamic> toJsonLite() => {
        'ratingKey': ratingKey,
        'key': key,
        'type': type,
        'title': title,
        'summary': summary,
        'thumb': thumb,
        'art': art,
        'parentThumb': parentThumb,
        'grandparentThumb': grandparentThumb,
        'grandparentArt': grandparentArt,
        'parentTitle': parentTitle,
        'grandparentTitle': grandparentTitle,
        'parentRatingKey': parentRatingKey,
        'grandparentRatingKey': grandparentRatingKey,
        'year': year,
        'index': index,
        'parentIndex': parentIndex,
        'duration': duration,
        'viewOffset': viewOffset,
        'viewCount': viewCount,
        'leafCount': leafCount,
        'viewedLeafCount': viewedLeafCount,
        'childCount': childCount,
        'lastViewedAt': lastViewedAt,
      };
}

class PlexHub {
  String title;
  final String identifier;
  List<PlexItem> items;
  String serverID, serverName;
  PlexHub({required this.title, required this.identifier, required this.items, this.serverID = '', this.serverName = ''});
  factory PlexHub.fromJson(Map<String, dynamic> j) => PlexHub(
        title: _str(j['title']) ?? '',
        identifier: _str(j['hubIdentifier']) ?? '',
        items: _list(j['Metadata']).map(PlexItem.fromJson).where((i) => i.ratingKey.isNotEmpty).toList(),
      );
  bool get isContinueWatching {
    final id = identifier.toLowerCase();
    // Current servers call it "home.continue"; older ones "home.ondeck" or "…continueWatching".
    return id == 'home.continue' ||
        id.endsWith('.continue') ||
        id.contains('continuewatching') ||
        id.contains('ondeck') ||
        id.contains('inprogress');
  }
}

class PlexContainer {
  final int? size, totalSize;
  final List<PlexItem> items;
  final List<PlexLibrary> directories;
  final List<PlexHub> hubs;
  PlexContainer({this.size, this.totalSize, this.items = const [], this.directories = const [], this.hubs = const []});

  factory PlexContainer.fromJson(Map<String, dynamic> root) {
    final j = (root['MediaContainer'] as Map?)?.cast<String, dynamic>() ?? const {};
    return PlexContainer(
      size: _int(j['size']),
      totalSize: _int(j['totalSize']),
      items: _list(j['Metadata']).map(PlexItem.fromJson).where((i) => i.ratingKey.isNotEmpty).toList(),
      directories: _list(j['Directory']).map(PlexLibrary.fromJson).toList(),
      hubs: _list(j['Hub']).map(PlexHub.fromJson).toList(),
    );
  }

  /// Marks everything with the server it came from.
  void stamp(String machineID, String serverName) {
    for (final i in items) {
      i.serverID = machineID;
    }
    for (final d in directories) {
      d.serverID = machineID;
    }
    for (final h in hubs) {
      h.serverID = machineID;
      h.serverName = serverName;
      for (final i in h.items) {
        i.serverID = machineID;
      }
    }
  }
}

/// "1:02:03" or "2:03".
String formatTime(double seconds) {
  if (!seconds.isFinite || seconds < 0) seconds = 0;
  final total = seconds.floor();
  final h = total ~/ 3600, m = (total % 3600) ~/ 60, s = total % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
}

/// "1 hr 5 min", "42 min".
String formatDuration(int ms) {
  final minutes = (ms / 60000).round();
  if (minutes < 60) return '${minutes < 1 ? 1 : minutes} min';
  final rest = minutes % 60;
  return rest == 0 ? '${minutes ~/ 60} hr' : '${minutes ~/ 60} hr $rest min';
}

/// "45 min", "1 hr 15 min".
String minutesText(int minutes) {
  if (minutes < 60) return '$minutes min';
  final rest = minutes % 60;
  return rest == 0 ? '${minutes ~/ 60} hr' : '${minutes ~/ 60} hr $rest min';
}
