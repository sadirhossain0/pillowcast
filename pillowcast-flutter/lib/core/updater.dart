import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'prefs.dart';

enum UpdatePhase { idle, checking, downloading, ready, upToDate, failed }

/// A release on GitHub with this platform's download.
class UpdateRelease {
  const UpdateRelease({required this.version, required this.download, this.sha256, this.notes});
  final String version;
  /// What's new: the release's notes from GitHub (Markdown), if it has any.
  final String? notes;
  final Uri download;
  /// The SHA-256 GitHub lists for the download, lowercase hex.
  final String? sha256;
}

/// Keeps Pillowcast up to date from the project's GitHub releases.
///
/// Windows: downloads a newer version in the background; "Restart to Update" (or the next launch)
/// swaps it in and reopens Pillowcast. Android and Android TV: downloads it, then opens Android's
/// installer, which asks before installing. Every download is checked against GitHub's checksum.
class Updater extends ChangeNotifier {
  Updater({
    required this.currentVersion,
    required this.assetName,
    http.Client? client,
    Uri? latestRelease,
    Future<Directory> Function()? storage,
    this.platform = UpdatePlatform.none,
  })  : _client = client ?? http.Client(),
        latestRelease = latestRelease ?? _defaultLatestRelease,
        _storage = storage ?? _defaultStorage;

  /// The app's updater, set up in main().
  static Updater? instance;

  static const repository = 'sadirhossain0/pillowcast';
  static const _apiOverride = String.fromEnvironment('PILLOWCAST_UPDATE_API');
  static final _defaultLatestRelease = Uri.parse(
      _apiOverride.isNotEmpty ? _apiOverride : 'https://api.github.com/repos/$repository/releases/latest');
  static const checkInterval = Duration(hours: 6);

  final String currentVersion;
  final String? assetName;
  final Uri latestRelease;
  final UpdatePlatform platform;
  final http.Client _client;
  final Future<Directory> Function() _storage;

  UpdatePhase phase = UpdatePhase.idle;
  String? message;
  String? readyVersion;
  /// The ready update's release notes, for "What's new".
  String? releaseNotes;
  File? readyFile;
  Timer? _timer;

  /// This platform's updater: Windows and Android; elsewhere it does nothing.
  factory Updater.forThisDevice(String currentVersion) {
    if (!kIsWeb && Platform.isWindows) {
      return Updater(currentVersion: currentVersion, assetName: 'Pillowcast-windows.zip', platform: UpdatePlatform.windows);
    }
    if (!kIsWeb && Platform.isAndroid) {
      return Updater(currentVersion: currentVersion, assetName: 'Pillowcast-android.apk', platform: UpdatePlatform.android);
    }
    return Updater(currentVersion: currentVersion, assetName: null);
  }

  bool get supported => assetName != null && platform != UpdatePlatform.none;
  bool get busy => phase == UpdatePhase.checking || phase == UpdatePhase.downloading;

  static Future<Directory> _defaultStorage() async {
    // Android shares this folder with the installer (res/xml/update_paths.xml).
    final base = !kIsWeb && Platform.isAndroid ? await getTemporaryDirectory() : await getApplicationSupportDirectory();
    return Directory('${base.path}${Platform.pathSeparator}updates');
  }

  // MARK: Versions

  /// "v1.2.0" → "1.2.0".
  static String normalize(String tag) => tag.startsWith('v') || tag.startsWith('V') ? tag.substring(1) : tag;

  /// Compares dotted version numbers: 1.10 is newer than 1.9, and 1.0 is the same as 1.0.0.
  static int compare(String a, String b) {
    List<int> parts(String v) => normalize(v)
        .split('+')
        .first
        .split('.')
        .map((p) => int.tryParse(RegExp(r'^\d*').stringMatch(p) ?? '') ?? 0)
        .toList();
    final x = parts(a), y = parts(b);
    for (var i = 0; i < (x.length > y.length ? x.length : y.length); i++) {
      final l = i < x.length ? x[i] : 0, r = i < y.length ? y[i] : 0;
      if (l != r) return l < r ? -1 : 1;
    }
    return 0;
  }

  /// Reads GitHub's "latest release" answer. Null when it has no download for [asset].
  static UpdateRelease? parseRelease(Map<String, dynamic> json, String asset) {
    final tag = json['tag_name'];
    final assets = json['assets'];
    if (tag is! String || assets is! List) return null;
    for (final a in assets) {
      if (a is Map && a['name'] == asset && a['browser_download_url'] is String) {
        final digest = a['digest'];
        final body = json['body'] is String ? (json['body'] as String).trim() : '';
        return UpdateRelease(
          notes: body.isEmpty ? null : body,
          version: normalize(tag),
          download: Uri.parse(a['browser_download_url'] as String),
          sha256: digest is String && digest.startsWith('sha256:') ? digest.substring(7).toLowerCase() : null,
        );
      }
    }
    return null;
  }

  // MARK: Schedule

  /// Checks a little after launch and then every few hours, when automatic updates are on.
  void start({Duration firstCheck = const Duration(seconds: 20)}) {
    if (!supported || _timer != null) return;
    Timer(firstCheck, _backgroundCheck);
    _timer = Timer.periodic(checkInterval, (_) => _backgroundCheck());
  }

  void _backgroundCheck() {
    if (!Prefs.instance.getBool(Prefs.autoUpdate) || busy || phase == UpdatePhase.ready) return;
    unawaited(check());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _set(UpdatePhase p, [String? text]) {
    phase = p;
    message = text;
    notifyListeners();
  }

  // MARK: Check and download

  Future<void> check() async {
    final asset = assetName;
    if (asset == null || busy) return;
    if (platform == UpdatePlatform.windows) {
      final problem = await windowsInstallProblem();
      if (problem != null) return _set(UpdatePhase.failed, problem);
    }
    _set(UpdatePhase.checking);
    try {
      final res = await _client.get(latestRelease, headers: {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'Pillowcast/$currentVersion',
      }).timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) throw const UpdateException("GitHub didn't answer the update check. Try again later.");
      final json = jsonDecode(res.body);
      final release = json is Map<String, dynamic> ? parseRelease(json, asset) : null;
      if (release == null) throw const UpdateException('The newest release has no download for this device.');
      if (compare(release.version, currentVersion) <= 0) return _set(UpdatePhase.upToDate);

      _set(UpdatePhase.downloading);
      final file = await _download(release, asset);
      readyVersion = release.version;
      releaseNotes = release.notes;
      readyFile = file;
      _set(UpdatePhase.ready);
    } on UpdateException catch (e) {
      _set(UpdatePhase.failed, e.message);
    } catch (e) {
      _set(UpdatePhase.failed, "Couldn't check for updates: $e");
    }
  }

  /// Downloads the release into the updates folder, checks it against GitHub's checksum, and
  /// records it as ready to install.
  Future<File> _download(UpdateRelease release, String asset) async {
    final dir = await _storage();
    if (await dir.exists()) await dir.delete(recursive: true);
    await dir.create(recursive: true);
    final file = File('${dir.path}${Platform.pathSeparator}$asset');

    final req = http.Request('GET', release.download)..headers['User-Agent'] = 'Pillowcast/$currentVersion';
    final res = await _client.send(req).timeout(const Duration(seconds: 60));
    if (res.statusCode != 200) throw const UpdateException("The update couldn't be downloaded.");
    final sink = file.openWrite();
    try {
      await res.stream.pipe(sink);
    } catch (_) {
      throw const UpdateException('The download was interrupted. Pillowcast will try again later.');
    }

    if (release.sha256 != null) {
      final actual = (await sha256.bind(file.openRead()).first).toString();
      if (actual != release.sha256) {
        await dir.delete(recursive: true);
        throw const UpdateException("The update didn't match GitHub's checksum, so it wasn't installed.");
      }
    }
    await File('${dir.path}${Platform.pathSeparator}staged.json')
        .writeAsString(jsonEncode({'version': release.version, 'file': file.path}));
    return file;
  }

  // MARK: Install

  /// Windows: installs the downloaded update and reopens Pillowcast. Android: opens the installer.
  Future<void> install() async {
    final file = readyFile, version = readyVersion;
    if (file == null || version == null) return;
    switch (platform) {
      case UpdatePlatform.windows:
        await _installWindows(file, relaunch: true);
      case UpdatePlatform.android:
        final outcome = await _channel.invokeMethod<String>('installApk', {'path': file.path}).catchError((_) => 'failed');
        if (outcome == 'permission') {
          _set(UpdatePhase.ready, 'Allow Pillowcast to install apps in the screen that opened, then choose Install again.');
        } else if (outcome != 'started') {
          _set(UpdatePhase.failed, "Android's installer couldn't be opened.");
        }
      case UpdatePlatform.none:
        break;
    }
  }

  static const _channel = MethodChannel('app.pillowcast/platform');

  /// Windows: an update downloaded earlier is installed as Pillowcast starts, before any window
  /// opens. Returns true when Pillowcast should exit so the installer can replace it.
  Future<bool> installStagedOnLaunch() async {
    if (platform != UpdatePlatform.windows || !Prefs.instance.getBool(Prefs.autoUpdate)) return false;
    try {
      final dir = await _storage();
      final marker = File('${dir.path}${Platform.pathSeparator}staged.json');
      if (!await marker.exists()) return false;
      final staged = jsonDecode(await marker.readAsString()) as Map<String, dynamic>;
      final file = File(staged['file'] as String);
      if (compare(staged['version'] as String, currentVersion) <= 0 || !await file.exists()) {
        await dir.delete(recursive: true);
        return false;
      }
      if (await windowsInstallProblem() != null) return false;
      return await _installWindows(file, relaunch: true, exitAfter: false);
    } catch (_) {
      return false;
    }
  }

  /// Why Pillowcast can't replace its own files, if it can't (for example in Program Files).
  static Future<String?> windowsInstallProblem() async {
    final dir = File(Platform.resolvedExecutable).parent;
    final probe = File('${dir.path}${Platform.pathSeparator}.pillowcast-update-check');
    try {
      await probe.writeAsString('');
      await probe.delete();
      return null;
    } catch (_) {
      return "Pillowcast can't update itself in ${dir.path}. Unzip it into a folder you can change, "
          'such as your Documents or Desktop.';
    }
  }

  /// Starts a PowerShell script that waits for Pillowcast to exit, copies the new files over the
  /// old ones, and reopens it.
  Future<bool> _installWindows(File zip, {required bool relaunch, bool exitAfter = true}) async {
    final exe = Platform.resolvedExecutable;
    final script = windowsScript(
      pid: pid,
      zip: zip.path,
      installDir: File(exe).parent.path,
      stagingDir: zip.parent.path,
      exe: exe,
      relaunch: relaunch,
    );
    final scriptFile = File('${Directory.systemTemp.path}${Platform.pathSeparator}pillowcast-update-$pid.ps1');
    try {
      await scriptFile.writeAsString(script);
      await Process.start(
        'powershell.exe',
        ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', scriptFile.path],
        mode: ProcessStartMode.detached,
      );
    } catch (e) {
      _set(UpdatePhase.failed, "The update couldn't be installed: $e");
      return false;
    }
    if (exitAfter) exit(0);
    return true;
  }

  /// The Windows install script. Public for tests.
  static String windowsScript({
    required int pid,
    required String zip,
    required String installDir,
    required String stagingDir,
    required String exe,
    required bool relaunch,
  }) {
    String q(String s) => "'${s.replaceAll("'", "''")}'";
    return '''
\$ErrorActionPreference = 'Continue'
\$app = Get-Process -Id $pid -ErrorAction SilentlyContinue
# Pillowcast didn't exit after all: leave it alone.
if (\$app -and -not \$app.WaitForExit(60000)) { 'Pillowcast is still running.'; exit 0 }
\$tmp = Join-Path ([IO.Path]::GetTempPath()) ('pillowcast-update-' + [guid]::NewGuid())
\$failed = 0
try {
  # .NET's own unzip: Expand-Archive breaks when another PowerShell's module path leaks in.
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  [IO.Compression.ZipFile]::ExtractToDirectory(${q(zip)}, \$tmp)
  # /IS /IT: replace every file, even one whose size and time look unchanged.
  robocopy \$tmp ${q(installDir)} /E /IS /IT /R:3 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
  'robocopy finished with code ' + \$LASTEXITCODE
  # robocopy codes 8 and up mean some files were not copied.
  if (\$LASTEXITCODE -ge 8) { \$failed = 1 }
} catch {
  'The update could not be installed: ' + \$_
  \$failed = 1
} finally {
  Remove-Item -LiteralPath \$tmp -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath ${q(stagingDir)} -Recurse -Force -ErrorAction SilentlyContinue
}
${relaunch ? 'Start-Process -FilePath ${q(exe)}' : ''}
exit \$failed
''';
  }
}

enum UpdatePlatform { none, windows, android }

class UpdateException implements Exception {
  const UpdateException(this.message);
  final String message;
  @override
  String toString() => message;
}
