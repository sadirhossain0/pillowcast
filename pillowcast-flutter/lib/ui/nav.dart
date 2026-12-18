import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/links.dart';
import '../core/plex_models.dart';
import '../player/player_controller.dart';
import '../player/player_screen.dart';
import '../state/app_model.dart';
import 'detail.dart';
import 'theme.dart';

final navigatorKey = GlobalKey<NavigatorState>();

/// A page that fades and rises into place.
Route<T> fadeRoute<T>(Widget page) => PageRouteBuilder<T>(
      transitionDuration: AppTheme.medium,
      reverseTransitionDuration: AppTheme.fast,
      pageBuilder: (_, _, _) => page,
      transitionsBuilder: (_, animation, _, child) {
        final curved = CurvedAnimation(parent: animation, curve: AppTheme.spring);
        return FadeTransition(
          opacity: curved,
          child: SlideTransition(
            position: Tween(begin: const Offset(0, 0.03), end: Offset.zero).animate(curved),
            child: child,
          ),
        );
      },
    );

/// Opens a movie, show, season, collection or playlist page; plays an extra straight away.
void openItem(BuildContext context, PlexItem item) {
  if (item.type == 'clip') {
    play(context, PlayRequest(ratingKey: item.ratingKey, serverID: item.serverID, resume: false));
    return;
  }
  Navigator.of(context).push(fadeRoute(DetailScreen(item: item)));
}

/// Plays an item: a video itself, a show's next episode, a playlist's first item.
Future<void> playItem(BuildContext context, PlexItem item, {bool isPrivate = false}) async {
  final app = context.read<AppModel>();
  final request = await app.requestFor(item, isPrivate: isPrivate);
  if (!context.mounted) return;
  if (request == null) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('There\'s nothing to play here yet.')));
    return;
  }
  play(context, request);
}

/// Opens the player. Only one plays at a time: a new request replaces what's playing.
Future<void> play(BuildContext context, PlayRequest request) => playFromAnywhere(request, context: context);

Future<void> playFromAnywhere(PlayRequest request, {BuildContext? context}) async {
  final nav = context != null ? Navigator.of(context, rootNavigator: true) : navigatorKey.currentState;
  if (nav == null) return;
  final current = PlayerRegistry.current;
  if (current != null) {
    // Replace what's playing rather than stacking players.
    nav.popUntil((r) => r.settings.name != PlayerScreen.routeName);
  }
  await nav.push(PageRouteBuilder(
    settings: const RouteSettings(name: PlayerScreen.routeName),
    transitionDuration: AppTheme.medium,
    reverseTransitionDuration: AppTheme.fast,
    pageBuilder: (_, _, _) => PlayerScreen(request: request),
    transitionsBuilder: (_, a, _, child) => FadeTransition(
      opacity: a,
      child: ScaleTransition(scale: Tween(begin: 1.04, end: 1.0).animate(CurvedAnimation(parent: a, curve: AppTheme.spring)), child: child),
    ),
  ));
}
