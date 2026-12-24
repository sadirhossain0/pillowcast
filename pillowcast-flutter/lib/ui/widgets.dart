import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/platform.dart';
import '../core/plex_models.dart';
import '../state/app_model.dart';
import 'manage.dart';
import 'theme.dart';

/// Artwork from a Plex server, faded in once loaded.
class NetImage extends StatelessWidget {
  const NetImage(this.url, {super.key, this.fit = BoxFit.cover, this.placeholder, this.cacheWidth});
  final String? url;
  final BoxFit fit;
  final Widget? placeholder;
  final int? cacheWidth;

  @override
  Widget build(BuildContext context) {
    final fallback = placeholder ?? const ColoredBox(color: AppTheme.card);
    if (url == null) return fallback;
    return Image.network(
      url!,
      fit: fit,
      cacheWidth: cacheWidth,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => fallback,
      frameBuilder: (context, child, frame, sync) {
        if (sync) return child;
        return Stack(fit: StackFit.passthrough, children: [
          fallback,
          AnimatedOpacity(opacity: frame == null ? 0 : 1, duration: AppTheme.medium, curve: Curves.easeOut, child: child),
        ]);
      },
    );
  }
}

/// A card that lifts on hover and glows when a TV remote or keyboard focuses it.
class FocusCard extends StatefulWidget {
  const FocusCard({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.radius = 12,
    this.autofocus = false,
    this.focusNode,
  });
  final Widget child;
  final VoidCallback? onTap, onLongPress;
  final double radius;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  State<FocusCard> createState() => _FocusCardState();
}

class _FocusCardState extends State<FocusCard> {
  bool _hover = false, _focus = false, _pressed = false;

  @override
  Widget build(BuildContext context) {
    final lifted = _hover || _focus;
    final scale = _pressed ? 0.97 : (_focus ? 1.06 : (_hover ? 1.03 : 1.0));
    return FocusableActionDetector(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      onShowHoverHighlight: (v) => setState(() => _hover = v),
      onShowFocusHighlight: (v) => setState(() => _focus = v),
      mouseCursor: SystemMouseCursors.click,
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) {
          widget.onTap?.call();
          return null;
        }),
      },
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.gameButtonA): ActivateIntent(),
      },
      child: GestureDetector(
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        onSecondaryTap: widget.onLongPress,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        child: AnimatedScale(
          scale: scale,
          duration: AppTheme.fast,
          curve: AppTheme.spring,
          child: AnimatedContainer(
            duration: AppTheme.fast,
            curve: AppTheme.spring,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(widget.radius),
              border: Border.all(color: _focus ? AppTheme.accent : Colors.transparent, width: 2.5),
              boxShadow: [
                if (lifted)
                  BoxShadow(
                    color: (_focus ? AppTheme.accent : Colors.black).withValues(alpha: _focus ? 0.45 : 0.5),
                    blurRadius: _focus ? 24 : 18,
                    offset: const Offset(0, 8),
                  ),
              ],
            ),
            child: ClipRRect(borderRadius: BorderRadius.circular(widget.radius - 1), child: widget.child),
          ),
        ),
      ),
    );
  }
}

/// A thin progress line along the bottom of a card.
class ProgressLine extends StatelessWidget {
  const ProgressLine(this.value, {super.key});
  final double value;
  @override
  Widget build(BuildContext context) => SizedBox(
        height: 4,
        child: Stack(children: [
          const Positioned.fill(child: ColoredBox(color: Color(0x66000000))),
          FractionallySizedBox(
            widthFactor: value.clamp(0, 1),
            child: DecoratedBox(decoration: BoxDecoration(gradient: AppTheme.accentGradient)),
          ),
        ]),
      );
}

/// A tall poster card: movies, shows, seasons, collections, playlists.
class PosterCard extends StatelessWidget {
  const PosterCard({super.key, required this.item, this.width = 150, this.onTap, this.autofocus = false, this.showTitle = true});
  final PlexItem item;
  final double width;
  final VoidCallback? onTap;
  final bool autofocus, showTitle;

  @override
  Widget build(BuildContext context) {
    final server = context.read<AppModel>().serverFor(item);
    final url = server?.imageURL(item.posterPath, 300, 450);
    final unwatched = item.unwatchedCount;
    return SizedBox(
      width: width,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        FocusCard(
          autofocus: autofocus,
          onTap: onTap,
          onLongPress: canManage(context.read<AppModel>(), item) ? () => showManageItem(context, item) : null,
          child: AspectRatio(
            aspectRatio: 2 / 3,
            child: Stack(fit: StackFit.expand, children: [
              NetImage(url, cacheWidth: 300, placeholder: _PosterPlaceholder(item.cardTitle)),
              if (item.progress != null) Positioned(left: 0, right: 0, bottom: 0, child: ProgressLine(item.progress!)),
              if (unwatched != null)
                Positioned(top: 6, right: 6, child: _Badge('$unwatched'))
              else if (!item.isWatched && item.isPlayable && item.progress == null)
                const Positioned(top: 6, right: 6, child: _UnwatchedDot()),
            ]),
          ),
        ),
        if (showTitle) ...[
          const SizedBox(height: 8),
          Text(item.cardTitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
          if (item.cardSubtitle.isNotEmpty)
            Text(item.cardSubtitle,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppTheme.subtle, fontSize: 12)),
        ],
      ]),
    );
  }
}

/// A wide card: Continue Watching, episodes, extras.
class LandscapeCard extends StatelessWidget {
  const LandscapeCard({super.key, required this.item, this.width = 280, this.onTap, this.onLongPress, this.autofocus = false, this.subtitle});
  final PlexItem item;
  final double width;
  final VoidCallback? onTap, onLongPress;
  final bool autofocus;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final server = context.read<AppModel>().serverFor(item);
    final url = server?.imageURL(item.landscapePath, 560, 316);
    return SizedBox(
      width: width,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        FocusCard(
          autofocus: autofocus,
          onTap: onTap,
          onLongPress: onLongPress,
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(fit: StackFit.expand, children: [
              NetImage(url, cacheWidth: 560, placeholder: _PosterPlaceholder(item.cardTitle)),
              if (item.progress != null) Positioned(left: 0, right: 0, bottom: 0, child: ProgressLine(item.progress!)),
              if (item.isWatched && item.type == 'episode') const Positioned(top: 6, right: 6, child: _WatchedCheck()),
            ]),
          ),
        ),
        const SizedBox(height: 8),
        Text(item.cardTitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
        Text(subtitle ?? item.remainingText ?? item.cardSubtitle,
            maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppTheme.subtle, fontSize: 12)),
      ]),
    );
  }
}

class _PosterPlaceholder extends StatelessWidget {
  const _PosterPlaceholder(this.title);
  final String title;
  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: [AppTheme.surface, AppTheme.bar], begin: Alignment.topLeft, end: Alignment.bottomRight),
        ),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Text(title, textAlign: TextAlign.center, maxLines: 3, style: const TextStyle(color: AppTheme.faint, fontSize: 13)),
          ),
        ),
      );
}

class _Badge extends StatelessWidget {
  const _Badge(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(gradient: AppTheme.accentGradient, borderRadius: BorderRadius.circular(10)),
        child: Text(text, style: const TextStyle(color: Colors.black, fontSize: 11, fontWeight: FontWeight.w700)),
      );
}

class _UnwatchedDot extends StatelessWidget {
  const _UnwatchedDot();
  @override
  Widget build(BuildContext context) => Container(
        width: 10,
        height: 10,
        decoration: BoxDecoration(gradient: AppTheme.accentGradient, shape: BoxShape.circle),
      );
}

class _WatchedCheck extends StatelessWidget {
  const _WatchedCheck();
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(2),
        decoration: const BoxDecoration(color: Color(0xAA000000), shape: BoxShape.circle),
        child: Icon(Icons.check, size: 14, color: AppTheme.accent),
      );
}

/// A titled, horizontally scrolling row of cards.
class Shelf extends StatelessWidget {
  const Shelf({super.key, required this.title, required this.children, this.trailing, this.height});
  final String title;
  final Widget? trailing;
  final List<Widget> children;
  final double? height;

  @override
  Widget build(BuildContext context) {
    final pad = pagePadding(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: EdgeInsets.fromLTRB(pad, 22, pad, 10),
        child: Row(children: [
          Expanded(child: Text(title, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700))),
          ?trailing,
        ]),
      ),
      SizedBox(
        height: height,
        child: FocusTraversalGroup(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            clipBehavior: Clip.none,
            padding: EdgeInsets.symmetric(horizontal: pad),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [for (final c in children) Padding(padding: const EdgeInsets.only(right: 16), child: c)],
            ),
          ),
        ),
      ),
    ]);
  }
}

double pagePadding(BuildContext context) {
  final w = MediaQuery.sizeOf(context).width;
  if (DevicePlatform.isTV) return 48;
  return w < 600 ? 16 : 32;
}

/// A small green or red dot: whether a server is reachable.
class ServerDot extends StatelessWidget {
  const ServerDot({super.key, required this.state});
  final ServerState state;
  @override
  Widget build(BuildContext context) {
    if (state.isConnecting) {
      return const SizedBox(width: 8, height: 8, child: CircularProgressIndicator(strokeWidth: 1.5));
    }
    return Tooltip(
      message: state.isOnline ? 'Online' : (state.error ?? 'Offline'),
      child: Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(color: state.isOnline ? AppTheme.online : AppTheme.offline, shape: BoxShape.circle),
      ),
    );
  }
}

/// A gradient pill button: the main action on a page.
class PrimaryButton extends StatelessWidget {
  const PrimaryButton({super.key, required this.label, required this.icon, this.onPressed, this.autofocus = false});
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool autofocus;
  @override
  Widget build(BuildContext context) => FocusCard(
        autofocus: autofocus,
        radius: 26,
        onTap: onPressed,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
          decoration: BoxDecoration(gradient: AppTheme.accentGradient),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, color: Colors.black, size: 22),
            const SizedBox(width: 8),
            Text(label, style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w700, fontSize: 15)),
          ]),
        ),
      );
}

/// A quieter pill button beside [PrimaryButton].
class SecondaryButton extends StatelessWidget {
  const SecondaryButton({super.key, required this.label, required this.icon, this.onPressed});
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  @override
  Widget build(BuildContext context) => FocusCard(
        radius: 26,
        onTap: onPressed,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          color: const Color(0x1FFFFFFF),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 20),
            const SizedBox(width: 8),
            Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
          ]),
        ),
      );
}

/// Loading, empty and error states, the same everywhere.
class StatusMessage extends StatelessWidget {
  const StatusMessage({super.key, required this.text, this.icon, this.action, this.onAction, this.loading = false});
  final String text;
  final IconData? icon;
  final String? action;
  final VoidCallback? onAction;
  final bool loading;
  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (loading)
              const SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 2.5))
            else if (icon != null)
              Icon(icon, size: 44, color: AppTheme.faint),
            const SizedBox(height: 16),
            Text(text, textAlign: TextAlign.center, style: const TextStyle(color: AppTheme.subtle, fontSize: 15)),
            if (action != null) ...[
              const SizedBox(height: 18),
              SecondaryButton(label: action!, icon: Icons.refresh, onPressed: onAction),
            ],
          ]),
        ),
      );
}
