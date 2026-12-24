import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pillowcast/core/plex_models.dart';
import 'package:pillowcast/core/prefs.dart';
import 'package:pillowcast/state/app_model.dart';
import 'package:pillowcast/ui/person.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('posters and their titles fit the grid at every width and text size', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await Prefs.load();
    final app = AppModel();
    final items = [
      for (var i = 0; i < 12; i++)
        PlexItem.fromJson({'ratingKey': '$i', 'type': 'movie', 'title': 'Movie $i', 'year': 2000 + i}),
    ];
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final overflowing = <String>[];
    for (final text in [1.0, 1.3]) {
      for (var width = 340.0; width <= 1300; width += 12) {
        tester.view.physicalSize = Size(width, 700);
        await tester.pumpWidget(ChangeNotifierProvider.value(
          value: app,
          child: MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(size: Size(width, 700), textScaler: TextScaler.linear(text)),
              child: Scaffold(body: CustomScrollView(slivers: [PosterGrid(items: items)])),
            ),
          ),
        ));
        final error = tester.takeException();
        if (error != null) overflowing.add('width $width, text ×$text: ${'$error'.split('\n').first}');
      }
    }
    expect(overflowing, isEmpty);
    await tester.pumpWidget(const SizedBox());
    app.dispose();
  });
}
