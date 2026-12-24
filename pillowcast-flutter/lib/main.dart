import 'dart:async';
import 'dart:io';

import 'package:app_links/app_links.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

import 'core/links.dart';
import 'core/platform.dart';
import 'core/plex_api.dart';
import 'core/prefs.dart';
import 'core/updater.dart';
import 'player/activity.dart';
import 'player/window_modes.dart';
import 'state/app_model.dart';
import 'state/link_runner.dart';
import 'ui/nav.dart';
import 'ui/shell.dart';
import 'ui/sign_in.dart';
import 'ui/theme.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  await Prefs.load();
  await DevicePlatform.init();
  await WindowModes.initDesktop();
  try {
    PlexIdentity.version = (await PackageInfo.fromPlatform()).version;
  } catch (_) {}
  PlexIdentity.deviceKind = switch (DevicePlatform.kind) {
    DeviceKind.tv => 'Android TV',
    DeviceKind.phone => 'Android',
    DeviceKind.desktop => 'PC',
  };
  // Windows: an update downloaded last time installs now, and Pillowcast reopens as the new version.
  final updater = Updater.instance = Updater.forThisDevice(PlexIdentity.version);
  if (await updater.installStagedOnLaunch()) exit(0);
  updater.start();
  unawaited(DevicePlatform.registerLinkScheme());

  // `pillowcast --play-url <url>` plays a stream without Plex: for trying the player out.
  final i = args.indexOf('--play-url');
  final testURL = i >= 0 && i + 1 < args.length ? args[i + 1] : null;
  final firstLink = args.where((a) => a.startsWith('pillowcast:')).firstOrNull;

  runApp(PillowcastApp(app: AppModel(), testURL: testURL, firstLink: firstLink));
}

class PillowcastApp extends StatefulWidget {
  const PillowcastApp({super.key, required this.app, this.testURL, this.firstLink, this.listenForLinks = true});
  final AppModel app;
  final String? testURL;
  final String? firstLink;
  final bool listenForLinks;

  @override
  State<PillowcastApp> createState() => _PillowcastAppState();
}

class _PillowcastAppState extends State<PillowcastApp> {
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  StreamSubscription? _links, _notices;
  late final _runner = LinkRunner(widget.app);

  /// Colours are read straight from [AppTheme], so everything on screen is drawn again when the look changes.
  void _lookChanged() {
    final look = Look.named(Prefs.instance.getString(Prefs.look));
    if (look == AppTheme.look || !mounted) return;
    AppTheme.look = look;
    void redraw(Element e) {
      e.markNeedsBuild();
      e.visitChildren(redraw);
    }

    setState(() {});
    context.visitChildElements(redraw);
  }

  @override
  void initState() {
    super.initState();
    AppTheme.look = Look.named(Prefs.instance.getString(Prefs.look));
    Prefs.instance.addListener(_lookChanged);
    _notices = widget.app.notices.stream.listen((text) {
      _messenger.currentState?.showSnackBar(SnackBar(content: Text(text)));
    });
    if (widget.testURL != null) {
      widget.app.phase = Phase.signedOut;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        playFromAnywhere(PlayRequest(ratingKey: 'test', resume: false, testURL: widget.testURL));
      });
    } else {
      widget.app.bootstrap();
    }
    if (widget.firstLink != null) {
      final uri = Uri.tryParse(widget.firstLink!);
      if (uri != null) _runner.run(uri);
    }
    if (widget.listenForLinks) _listenForLinks();
  }

  void _listenForLinks() {
    try {
      // The link that opened the app arrives on this stream too.
      _links = AppLinks().uriLinkStream.listen((uri) {
        if (uri.scheme == 'pillowcast' && uri.toString() != widget.firstLink) _runner.run(uri);
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    Prefs.instance.removeListener(_lookChanged);
    _links?.cancel();
    _notices?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: widget.app),
        ChangeNotifierProvider.value(value: Prefs.instance),
        ChangeNotifierProvider.value(value: Updater.instance ??= Updater(currentVersion: PlexIdentity.version, assetName: null)),
      ],
      child: Listener(
        // Any touch, click or scroll counts as someone being awake.
        onPointerDown: (_) => Activity.note(),
        onPointerHover: (_) => Activity.note(),
        onPointerSignal: (_) => Activity.note(),
        child: Focus(
          onKeyEvent: (_, _) {
            Activity.note();
            return KeyEventResult.ignored;
          },
          child: Shortcuts(
            shortcuts: const {
              // TV remotes: the centre button activates, like Enter.
              SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
            },
            child: MaterialApp(
              title: 'Pillowcast',
              debugShowCheckedModeBanner: false,
              theme: AppTheme.build(),
              darkTheme: AppTheme.build(),
              themeMode: ThemeMode.dark,
              navigatorKey: navigatorKey,
              scaffoldMessengerKey: _messenger,
              home: const _Root(),
            ),
          ),
        ),
      ),
    );
  }
}

class _Root extends StatelessWidget {
  const _Root();
  @override
  Widget build(BuildContext context) {
    final phase = context.select<AppModel, Phase>((a) => a.phase);
    return AnimatedSwitcher(
      duration: AppTheme.slow,
      switchInCurve: AppTheme.spring,
      transitionBuilder: (child, a) => FadeTransition(
        opacity: a,
        child: ScaleTransition(scale: Tween(begin: 1.02, end: 1.0).animate(a), child: child),
      ),
      child: phase == Phase.ready ? const Shell(key: ValueKey('shell')) : const SignInScreen(key: ValueKey('signin')),
    );
  }
}
