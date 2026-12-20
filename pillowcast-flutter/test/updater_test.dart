import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pillowcast/core/prefs.dart';
import 'package:pillowcast/core/updater.dart';
import 'package:pillowcast/ui/shell.dart' show releaseNoteLines;
import 'package:shared_preferences/shared_preferences.dart';

/// A stand-in for GitHub: the "latest release" answer and one download.
class FakeGitHub {
  late HttpServer server;
  String tag = 'v2.0.0';
  String assetName = 'Pillowcast-windows.zip';
  List<int> asset = utf8.encode('the new version');
  String? digest;
  int downloads = 0;

  Uri get latest => Uri.parse('http://127.0.0.1:${server.port}/latest');

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      if (req.uri.path == '/latest') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({
          'tag_name': tag,
          'assets': [
            {
              'name': assetName,
              'browser_download_url': 'http://127.0.0.1:${server.port}/download',
              'digest': ?digest,
            },
          ],
        }));
      } else if (req.uri.path == '/download') {
        downloads++;
        req.response.add(asset);
      } else {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });
  }

  String get correctDigest => 'sha256:${sha256.convert(asset)}';
}

void main() {
  late FakeGitHub github;
  late Directory storage;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs.load();
    github = FakeGitHub();
    await github.start();
    storage = await Directory.systemTemp.createTemp('pillowcast-updates-');
  });

  tearDown(() async {
    await github.server.close(force: true);
    if (await storage.exists()) await storage.delete(recursive: true);
  });

  Updater updater({String current = '1.0.0'}) => Updater(
        currentVersion: current,
        assetName: 'Pillowcast-windows.zip',
        latestRelease: github.latest,
        storage: () async => Directory('${storage.path}/updates'),
        platform: UpdatePlatform.windows,
      );

  group('versions', () {
    test('compares dotted numbers, not text', () {
      expect(Updater.compare('1.10.0', '1.9.0'), 1);
      expect(Updater.compare('v1.0.1', '1.0.0'), 1);
      expect(Updater.compare('1.0', '1.0.0'), 0);
      expect(Updater.compare('1.0.0+7', '1.0.0'), 0);
      expect(Updater.compare('0.9', '1.0'), -1);
    });

    test('reads the download for this device from the release', () {
      final release = Updater.parseRelease({
        'tag_name': 'v1.2.3',
        'assets': [
          {'name': 'Pillowcast-mac.zip', 'browser_download_url': 'https://example.com/mac'},
          {'name': 'Pillowcast-android.apk', 'browser_download_url': 'https://example.com/apk', 'digest': 'sha256:ABC'},
        ],
      }, 'Pillowcast-android.apk')!;
      expect(release.version, '1.2.3');
      expect(release.download.toString(), 'https://example.com/apk');
      expect(release.sha256, 'abc');
      expect(release.notes, isNull);
      final withNotes = Updater.parseRelease({
        'tag_name': 'v1.2.4',
        'body': '  ## Fixes\n- Subtitles   ',
        'assets': [
          {'name': 'Pillowcast-android.apk', 'browser_download_url': 'https://example.com/apk'},
        ],
      }, 'Pillowcast-android.apk')!;
      expect(withNotes.notes, '## Fixes\n- Subtitles');
      expect(releaseNoteLines('${withNotes.notes!}\n\nSee **[the docs](https://x)** and `code`.'), [
        (text: 'Fixes', heading: true),
        (text: '•  Subtitles', heading: false),
        (text: 'See the docs and code.', heading: false),
      ]);
      expect(Updater.parseRelease({'tag_name': 'v1', 'assets': []}, 'Pillowcast-android.apk'), isNull);
    });
  });

  group('check', () {
    test('up to date: nothing is downloaded', () async {
      github.tag = 'v1.0.0';
      final u = updater();
      await u.check();
      expect(u.phase, UpdatePhase.upToDate);
      expect(github.downloads, 0);
    });

    test('a newer version is downloaded, checked and made ready', () async {
      github.digest = github.correctDigest;
      final u = updater();
      await u.check();
      expect(u.phase, UpdatePhase.ready, reason: u.message);
      expect(u.readyVersion, '2.0.0');
      expect(await u.readyFile!.readAsString(), 'the new version');
      final staged = jsonDecode(await File('${storage.path}/updates/staged.json').readAsString());
      expect(staged['version'], '2.0.0');
    });

    test("a download that doesn't match GitHub's checksum is thrown away", () async {
      github.digest = 'sha256:${'0' * 64}';
      final u = updater();
      await u.check();
      expect(u.phase, UpdatePhase.failed);
      expect(u.message, contains('checksum'));
      expect(u.readyFile, isNull);
      expect(await Directory('${storage.path}/updates').exists(), isFalse);
    });

    test('a release without a download for this device is reported', () async {
      github.assetName = 'Pillowcast-mac.zip';
      final u = updater();
      await u.check();
      expect(u.phase, UpdatePhase.failed);
      expect(u.message, contains('no download'));
    });
  });

  test('the Windows script quotes paths safely', () {
    final script = Updater.windowsScript(
      pid: 42,
      zip: r"C:\Users\O'Brien\update.zip",
      installDir: r'C:\Apps\Pillowcast',
      stagingDir: r'C:\Temp\updates',
      exe: r'C:\Apps\Pillowcast\pillowcast.exe',
      relaunch: true,
    );
    expect(script, contains(r"ExtractToDirectory('C:\Users\O''Brien\update.zip', "));
    expect(script, contains(r"Start-Process -FilePath 'C:\Apps\Pillowcast\pillowcast.exe'"));
    expect(script, contains('Get-Process -Id 42'));
  });

  test('the Windows script installs the new files and reopens the app', () async {
    final root = await Directory.systemTemp.createTemp('pillowcast-install-');
    try {
      final install = await Directory('${root.path}\\Pillowcast').create();
      await File('${install.path}\\pillowcast.exe').writeAsString('old');
      await Directory('${install.path}\\data').create();
      await File('${install.path}\\data\\old.txt').writeAsString('kept');
      final marker = File('${root.path}\\relaunched.txt');
      await File('${install.path}\\relaunch.cmd').writeAsString('@echo relaunched> "${marker.path}"\r\n');

      final release = await Directory('${root.path}\\release\\data').create(recursive: true);
      await File('${release.parent.path}\\pillowcast.exe').writeAsString('new');
      await File('${release.path}\\new.txt').writeAsString('added');
      final staging = await Directory('${root.path}\\staging').create();
      final zip = '${staging.path}\\Pillowcast-windows.zip';
      final made = await Process.run('powershell.exe', [
        '-NoProfile',
        '-Command',
        "Compress-Archive -Path '${release.parent.path}\\*' -DestinationPath '$zip'",
      ]);
      expect(made.exitCode, 0, reason: '${made.stderr}');

      // A process that has already exited stands in for Pillowcast.
      final gone = await Process.start('cmd.exe', ['/c', 'exit']);
      await gone.exitCode;

      final script = File('${root.path}\\install.ps1');
      await script.writeAsString(Updater.windowsScript(
        pid: gone.pid,
        zip: zip,
        installDir: install.path,
        stagingDir: staging.path,
        exe: '${install.path}\\relaunch.cmd',
        relaunch: true,
      ));
      final ran = await Process.run(
          'powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', script.path]);
      expect(ran.exitCode, 0, reason: '${ran.stdout}\n${ran.stderr}');

      expect(await File('${install.path}\\pillowcast.exe').readAsString(), 'new', reason: '${ran.stdout}\n${ran.stderr}');
      expect(await File('${install.path}\\data\\new.txt').readAsString(), 'added');
      expect(await File('${install.path}\\data\\old.txt').exists(), isTrue);
      expect(await staging.exists(), isFalse);
      for (var i = 0; i < 50 && !await marker.exists(); i++) {
        await Future.delayed(const Duration(milliseconds: 200));
      }
      expect(await marker.exists(), isTrue, reason: 'the app should be reopened');
    } finally {
      await root.delete(recursive: true);
    }
  }, skip: !Platform.isWindows ? 'Runs on Windows' : false);
}
