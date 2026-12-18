import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver.dart';

/// Runs the integration test on a device and saves the screenshots it sends back.
Future<void> main() => integrationDriver(responseDataCallback: (data) async {
      final shots = (data?['screenshots'] as Map?) ?? const {};
      final dir = Directory(Platform.environment['SCREENSHOT_DIR'] ?? 'build/screenshots')..createSync(recursive: true);
      for (final e in shots.entries) {
        File('${dir.path}/${e.key}.png').writeAsBytesSync(base64Decode(e.value as String));
      }
      stdout.writeln('Saved ${shots.length} screenshots to ${dir.path}');
    });
