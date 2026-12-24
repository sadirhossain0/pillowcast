import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/bedtime.dart';
import '../core/links.dart';
import '../core/plex_api.dart';
import '../core/plex_models.dart';
import '../core/prefs.dart';
import '../core/recovery.dart';

/// One of the account's servers and how connecting to it went.
class ServerState {
  ServerState(this.resource);
  final PlexResource resource;
  PlexServer? connection;
  List<PlexLibrary> libraries = [];
  bool isConnecting = true;
  String? error;

  String get id => resource.clientIdentifier;
  String get name => resource.name;
  bool get isOnline => connection != null;
}

enum Phase { starting, signedOut, awaitingApproval, loading, ready, failed }

/// Sign-in, servers, libraries and profiles: everything the browsing screens need.
class AppModel extends ChangeNotifier {
  AppModel({SecretStore? secrets, this.openBrowser}) : _secrets = secrets ?? SecretStore() {
    _sleepWatch = SleepWatch(() => unawaited(_wokeFromSleep()));
  }

  final SecretStore _secrets;
  late final SleepWatch _sleepWatch;
  bool _disposed = false;
  /// Opens the Plex sign-in page. Tests leave the browser closed.
  final Future<void> Function(Uri)? openBrowser;

  Phase phase = Phase.starting;
  String message = '';
  /// While signing in on a TV: the code to type at plex.tv/link.
  String? linkCode;
  Uri? authURL;
  PlexUser? user;
  List<ServerState> servers = [];
  List<PlexHomeUser> profiles = [];
  String? activeProfileUUID;
  /// Bumped to make screens reload what they show.
  int refreshID = 0;
  /// A message to show once, such as a link that wasn't understood.
  final notices = StreamController<String>.broadcast();

  String? _token, _accountToken;
  Timer? _pinPoll;
  bool _signInCancelled = false;

  static const _tokenKey = 'plex-user-token';
  static const _profileTokenKey = 'plex-profile-token';
  static const _activeProfileKey = 'activeProfileUUID';
  static const _serverURIsKey = 'serverURIs';

  List<PlexServer> get connectedServers => [for (final s in servers) if (s.connection != null) s.connection!];
  /// Servers that didn't answer (not those still connecting).
  List<ServerState> get offlineServers => servers.where((s) => !s.isOnline && !s.isConnecting).toList();
  PlexServer? get server => connectedServers.firstOrNull;
  List<PlexLibrary> get libraries => [for (final s in servers) ...s.libraries];
  bool get hasSeveralServers => servers.length > 1;
  bool get isSignedIn => _token != null;

  PlexServer? serverById(String? id) {
    if (id == null || id.isEmpty) return server;
    return connectedServers.where((s) => s.machineID == id).firstOrNull;
  }

  PlexServer? serverFor(PlexItem item) => serverById(item.serverID);
  String? serverName(String id) => servers.where((s) => s.id == id).firstOrNull?.name;

  void notice(String text) => notices.add(text);

  void _set(Phase p, [String msg = '']) {
    phase = p;
    message = msg;
    notifyListeners();
  }

  // MARK: Sign-in

  /// Reads the saved sign-in, then connects. Called once at launch.
  Future<void> bootstrap() async {
    _accountToken = await _secrets.read(_tokenKey);
    if (_accountToken == null || _accountToken!.isEmpty) {
      _accountToken = null;
      return _set(Phase.signedOut);
    }
    activeProfileUUID = Prefs.instance.getStringOrNull(_activeProfileKey);
    final profileToken = activeProfileUUID == null ? null : await _secrets.read(_profileTokenKey);
    _token = profileToken ?? _accountToken;
    if (profileToken == null) activeProfileUUID = null;
    await loadServers();
  }

  /// Starts sign-in. On a computer or phone, a browser opens at plex.tv; on a TV, a code to type at
  /// plex.tv/link appears.
  Future<void> signIn({bool tv = false}) async {
    _signInCancelled = false;
    _pinPoll?.cancel();
    try {
      final pin = await PlexTV.createPin(strong: !tv);
      linkCode = tv ? pin.code : null;
      authURL = tv ? null : PlexTV.authURL(pin.code);
      _set(Phase.awaitingApproval);
      if (authURL != null) {
        final open = openBrowser ?? (u) => launchUrl(u, mode: LaunchMode.externalApplication);
        await open(authURL!);
      }
      final started = DateTime.now();
      _pinPoll = Timer.periodic(const Duration(seconds: 2), (t) async {
        if (_signInCancelled) return t.cancel();
        if (DateTime.now().difference(started) > const Duration(minutes: 15)) {
          t.cancel();
          return _set(Phase.signedOut);
        }
        try {
          final status = await PlexTV.checkPin(pin.id);
          final token = status.authToken;
          if (token != null && token.isNotEmpty && !_signInCancelled && phase == Phase.awaitingApproval) {
            t.cancel();
            await _signedIn(token);
          }
        } catch (_) {}
      });
    } catch (e) {
      _set(Phase.failed, 'Couldn\'t start signing in. $e');
    }
  }

  Future<void> _signedIn(String token) async {
    await _secrets.write(_tokenKey, token);
    _accountToken = token;
    _token = token;
    linkCode = null;
    authURL = null;
    await loadServers();
  }

  void cancelSignIn() {
    _signInCancelled = true;
    _pinPoll?.cancel();
    linkCode = null;
    authURL = null;
    _set(Phase.signedOut);
  }

  Future<void> signOut() async {
    _pinPoll?.cancel();
    await _secrets.delete(_tokenKey);
    await _secrets.delete(_profileTokenKey);
    Prefs.instance.remove(_activeProfileKey);
    _token = null;
    _accountToken = null;
    activeProfileUUID = null;
    user = null;
    servers = [];
    profiles = [];
    _set(Phase.signedOut);
  }

  // MARK: Servers

  /// Finds the account's servers and connects to all at once. Opens as soon as the first answers.
  Future<void> loadServers() async {
    final token = _token;
    if (token == null) return _set(Phase.signedOut);
    _set(Phase.loading, 'Finding your Plex servers…');
    List<PlexResource> resources;
    try {
      final account = PlexTV.user(token).then<PlexUser?>((u) => u).catchError((_) => null);
      resources = (await PlexTV.resources(token)).where((r) => r.isServer).toList();
      user = await account;
    } on PlexException catch (e) {
      if (e.status == 401 || e.status == 422) {
        if (activeProfileUUID != null && _accountToken != null) {
          await _clearProfile();
          _token = _accountToken;
          return loadServers();
        }
        return signOut();
      }
      return _set(Phase.failed, 'Couldn\'t reach plex.tv. $e');
    } catch (e) {
      return _set(Phase.failed, 'Couldn\'t reach plex.tv. $e');
    }
    unawaited(loadProfiles());

    resources.sort((a, b) {
      final o = (a.owned ? 0 : 1).compareTo(b.owned ? 0 : 1);
      return o != 0 ? o : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    if (resources.isEmpty) return _set(Phase.failed, 'No Plex Media Servers are linked to this account.');
    servers = resources.map(ServerState.new).toList();
    _set(Phase.loading,
        resources.length == 1 ? 'Connecting to ${resources.first.name}…' : 'Connecting to your ${resources.length} servers…');

    final saved = _savedURIs();
    await Future.wait([
      for (final state in servers)
        _connect(state, token, saved[state.id]).then((_) {
          if (state.connection != null) {
            saved[state.id] = state.connection!.baseURL.toString();
            if (phase != Phase.ready) {
              refreshID++;
              phase = Phase.ready;
            }
          }
          notifyListeners();
        }),
    ]);
    Prefs.instance.setString(_serverURIsKey, jsonEncode(saved));

    if (connectedServers.isEmpty) {
      final names = servers.map((s) => s.name).join(' and ');
      _set(Phase.failed, 'Couldn\'t reach $names. ${servers.firstOrNull?.error ?? ''}');
    }
  }

  Map<String, String> _savedURIs() {
    try {
      final raw = Prefs.instance.getStringOrNull(_serverURIsKey);
      if (raw != null) return (jsonDecode(raw) as Map).cast<String, String>();
    } catch (_) {}
    return {};
  }

  Future<void> _connect(ServerState state, String token, String? preferred) async {
    state.isConnecting = true;
    state.error = null;
    try {
      final connection = await PlexConnector.connect(state.resource, token, preferredURI: preferred);
      final sections = await connection.libraries();
      state.connection = connection;
      state.libraries = sections.where((l) => l.isVideo).toList();
    } catch (e) {
      state.connection = null;
      state.libraries = [];
      state.error = e.toString();
    }
    state.isConnecting = false;
  }

  /// The server, if it answers now. Looks for it again when it doesn't: its address can have changed.
  Future<PlexServer?> freshServer(String id) async {
    final known = serverById(id);
    if (known != null) {
      try {
        await Http.data(known.url('/identity'), token: known.token, timeout: const Duration(seconds: 5));
        return known;
      } catch (_) {}
    }
    await reconnect(id);
    return serverById(id);
  }

  /// The network takes a moment to come back after sleep.
  Future<void> _wokeFromSleep() async {
    for (final wait in [3, 5, 10, 20]) {
      await Future<void>.delayed(Duration(seconds: wait));
      if (_disposed || _token == null || servers.isEmpty) return;
      final found = await Future.wait([for (final s in [...servers]) freshServer(s.id)]);
      if (_disposed || found.every((s) => s != null)) return;
    }
  }

  /// Tries a server that didn't answer again.
  Future<void> reconnect(String id) async {
    final token = _token;
    final state = servers.where((s) => s.id == id).firstOrNull;
    if (token == null || state == null) return;
    state.isConnecting = true;
    notifyListeners();
    await _connect(state, token, null);
    if (state.connection != null && phase != Phase.ready) phase = Phase.ready;
    refreshID++;
    notifyListeners();
  }

  // MARK: Plex Home profiles

  Future<void> loadProfiles() async {
    final token = _accountToken;
    if (token == null) return;
    try {
      profiles = await PlexTV.homeUsers(token);
    } catch (_) {
      profiles = [];
    }
    notifyListeners();
  }

  /// The profile in use: the one switched to, else the account's own.
  PlexHomeUser? get activeProfile =>
      profiles.where((p) => p.uuid == activeProfileUUID).firstOrNull ?? profiles.where((p) => p.isAdmin).firstOrNull;

  /// Switches profile. Throws with a readable message when a PIN is missing or wrong.
  Future<void> switchProfile(PlexHomeUser profile, String? pin) async {
    final accountToken = _accountToken;
    if (accountToken == null) return;
    final profileToken = await PlexTV.switchHomeUser(profile, pin, accountToken);
    if (profile.isAdmin) {
      await _clearProfile();
      activeProfileUUID = profile.uuid;
    } else {
      await _secrets.write(_profileTokenKey, profileToken);
      Prefs.instance.setString(_activeProfileKey, profile.uuid);
      activeProfileUUID = profile.uuid;
    }
    _token = profile.isAdmin ? accountToken : profileToken;
    servers = [];
    await loadServers();
  }

  Future<void> _clearProfile() async {
    await _secrets.delete(_profileTokenKey);
    Prefs.instance.remove(_activeProfileKey);
    activeProfileUUID = null;
  }

  // MARK: Library actions

  void refresh() {
    refreshID++;
    notifyListeners();
  }

  Future<void> setWatched(PlexItem item, bool watched) async {
    try {
      await serverFor(item)?.setWatched(item.ratingKey, watched);
    } catch (e) {
      notice('Couldn\'t update ${item.title}. $e');
    }
    refresh();
  }

  /// For a show or season, the episode Play should start: the one in progress, else the first unwatched.
  Future<PlexItem?> episodeToPlay(PlexItem item) async {
    final server = serverFor(item);
    if (server == null) return null;
    try {
      final episodes = item.type == 'season' ? await server.children(item.ratingKey) : await server.allLeaves(item.ratingKey);
      return episodes.where((e) => e.progress != null).firstOrNull ??
          episodes.where((e) => !e.isWatched).firstOrNull ??
          episodes.firstOrNull;
    } catch (_) {
      return null;
    }
  }

  /// What Play means for any item: a video itself, a show's next episode, a playlist's first item.
  Future<PlayRequest?> requestFor(PlexItem item, {bool isPrivate = false}) async {
    if (item.isPlayable) {
      return PlayRequest(ratingKey: item.ratingKey, serverID: item.serverID, isPrivate: isPrivate);
    }
    if (item.isContainer) {
      final ep = await episodeToPlay(item);
      return ep == null ? null : PlayRequest(ratingKey: ep.ratingKey, serverID: ep.serverID, isPrivate: isPrivate);
    }
    if (item.isPlaylist) {
      final items = await serverFor(item)?.playlistItems(item.ratingKey).catchError((_) => <PlexItem>[]) ?? [];
      final first = items.where((i) => i.isPlayable).firstOrNull;
      return first == null
          ? null
          : PlayRequest(ratingKey: first.ratingKey, serverID: first.serverID, playlistKey: item.ratingKey, isPrivate: isPrivate);
    }
    return null;
  }

  /// Called when the player closes: waits a moment so the server has saved the final position.
  void playbackDidEnd() {
    Future.delayed(const Duration(milliseconds: 1500), refresh);
  }

  /// Waits, while starting up, until a server is connected. False when that won't happen.
  Future<bool> waitUntilReady({Duration timeout = const Duration(seconds: 30)}) async {
    final end = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(end)) {
      if (phase == Phase.ready && connectedServers.isNotEmpty) return true;
      if (phase == Phase.signedOut || phase == Phase.awaitingApproval || phase == Phase.failed) return false;
      await Future.delayed(const Duration(milliseconds: 250));
    }
    return false;
  }

  /// What a link means: a show's next episode, or the best-matching title.
  Future<PlexItem?> findForShortcut(String text, {required bool showsOnly}) async {
    var results = <PlexItem>[];
    for (final s in connectedServers) {
      try {
        results.addAll(await s.search(text));
      } catch (_) {}
    }
    if (showsOnly) results = results.where((i) => i.type == 'show').toList();
    final wanted = text.toLowerCase();
    final pick = results.where((i) => i.title.toLowerCase() == wanted).firstOrNull ?? results.firstOrNull;
    if (pick == null) return null;
    if (pick.isContainer) return episodeToPlay(pick);
    return pick.isPlayable ? pick : null;
  }

  /// Plays from the last moment you were awake. Unless you said they count, the videos you slept
  /// through go back to unwatched first.
  Future<PlayRequest> resumeDoze(DozeRecord record) async {
    if (record.needsAnswer) await SleepJournal.shared.keepUnwatched(record, serverById);
    SleepJournal.shared.update(record.id, (r) {
      r.answered = true;
      r.bannerDismissed = true;
    });
    return PlayRequest(ratingKey: record.item.ratingKey, serverID: record.item.serverID, startAt: record.position);
  }

  @override
  void dispose() {
    _disposed = true;
    _sleepWatch.dispose();
    _pinPoll?.cancel();
    notices.close();
    super.dispose();
  }
}
