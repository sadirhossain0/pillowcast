import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/platform.dart';
import '../state/app_model.dart';
import 'theme.dart';
import 'widgets.dart';

/// The moon-and-pillow mark.
class Logo extends StatelessWidget {
  const Logo({super.key, this.size = 96});
  final double size;
  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(size * 0.24),
          boxShadow: [BoxShadow(color: AppTheme.accent.withValues(alpha: 0.35), blurRadius: size * 0.4)],
        ),
        child: Image.asset('assets/logo.png', width: size, height: size, filterQuality: FilterQuality.medium),
      );
}

/// Starting up, signing in, and anything that went wrong before the libraries appear.
class SignInScreen extends StatelessWidget {
  const SignInScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppModel>();
    final Widget body = switch (app.phase) {
      Phase.awaitingApproval when app.linkCode != null => _TVCode(code: app.linkCode!),
      Phase.awaitingApproval => const _Waiting(),
      Phase.starting || Phase.loading => StatusMessage(text: app.message.isEmpty ? 'Starting…' : app.message, loading: true),
      Phase.failed => _Failed(message: app.message),
      _ => const _Welcome(),
    };
    return Scaffold(
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: RadialGradient(center: Alignment(0, -0.6), radius: 1.2, colors: [Color(0xFF221D45), AppTheme.background]),
        ),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: AnimatedSwitcher(
                duration: AppTheme.medium,
                switchInCurve: AppTheme.spring,
                transitionBuilder: (child, a) => FadeTransition(
                  opacity: a,
                  child: ScaleTransition(scale: Tween(begin: 0.97, end: 1.0).animate(a), child: child),
                ),
                child: KeyedSubtree(key: ValueKey('${app.phase}${app.linkCode}'), child: body),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Welcome extends StatelessWidget {
  const _Welcome();
  @override
  Widget build(BuildContext context) => Column(mainAxisSize: MainAxisSize.min, children: [
        const Logo(),
        const SizedBox(height: 28),
        Text('Pillowcast', style: Theme.of(context).textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 10),
        const Text(
          'Your Plex library, made for falling asleep to a show.',
          textAlign: TextAlign.center,
          style: TextStyle(color: AppTheme.subtle, fontSize: 16),
        ),
        const SizedBox(height: 36),
        PrimaryButton(
          autofocus: true,
          icon: Icons.login_rounded,
          label: 'Sign in with Plex',
          onPressed: () => context.read<AppModel>().signIn(tv: DevicePlatform.isTV),
        ),
        const SizedBox(height: 18),
        Text(
          DevicePlatform.isTV
              ? 'You\'ll get a code to enter at plex.tv/link on your phone or computer.'
              : 'You sign in on plex.tv in your browser, so Pillowcast never sees your password.',
          textAlign: TextAlign.center,
          style: const TextStyle(color: AppTheme.faint, fontSize: 13),
        ),
      ]);
}

class _Waiting extends StatelessWidget {
  const _Waiting();
  @override
  Widget build(BuildContext context) {
    final app = context.read<AppModel>();
    return Column(mainAxisSize: MainAxisSize.min, children: [
      const Logo(size: 72),
      const SizedBox(height: 28),
      const SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2.5)),
      const SizedBox(height: 20),
      const Text('Finish signing in on plex.tv', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
      const Text('Your browser opened the Plex sign-in page. Pillowcast continues on its own once you\'re signed in.',
          textAlign: TextAlign.center, style: TextStyle(color: AppTheme.subtle)),
      const SizedBox(height: 24),
      Wrap(spacing: 12, runSpacing: 12, alignment: WrapAlignment.center, children: [
        if (app.authURL != null)
          SecondaryButton(
            icon: Icons.copy,
            label: 'Copy Sign-in Link',
            onPressed: () {
              Clipboard.setData(ClipboardData(text: app.authURL.toString()));
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied. Paste it into your browser.')));
            },
          ),
        SecondaryButton(icon: Icons.close, label: 'Cancel', onPressed: app.cancelSignIn),
      ]),
    ]);
  }
}

class _TVCode extends StatelessWidget {
  const _TVCode({required this.code});
  final String code;
  @override
  Widget build(BuildContext context) => Column(mainAxisSize: MainAxisSize.min, children: [
        const Logo(size: 72),
        const SizedBox(height: 24),
        const Text('On your phone or computer, go to', style: TextStyle(color: AppTheme.subtle, fontSize: 18)),
        const SizedBox(height: 6),
        const Text('plex.tv/link', style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: AppTheme.accent)),
        const SizedBox(height: 16),
        const Text('and enter this code:', style: TextStyle(color: AppTheme.subtle, fontSize: 18)),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
          decoration: BoxDecoration(color: AppTheme.card, borderRadius: BorderRadius.circular(16)),
          child: Text(code, style: const TextStyle(fontSize: 54, fontWeight: FontWeight.w800, letterSpacing: 14)),
        ),
        const SizedBox(height: 24),
        SecondaryButton(icon: Icons.close, label: 'Cancel', onPressed: context.read<AppModel>().cancelSignIn),
      ]);
}

class _Failed extends StatelessWidget {
  const _Failed({required this.message});
  final String message;
  @override
  Widget build(BuildContext context) {
    final app = context.read<AppModel>();
    return Column(mainAxisSize: MainAxisSize.min, children: [
      const Icon(Icons.cloud_off_rounded, size: 56, color: AppTheme.faint),
      const SizedBox(height: 16),
      Text(message, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16)),
      const SizedBox(height: 24),
      Wrap(spacing: 12, runSpacing: 12, alignment: WrapAlignment.center, children: [
        PrimaryButton(
          autofocus: true,
          icon: Icons.refresh,
          label: 'Try Again',
          onPressed: () => app.isSignedIn ? app.loadServers() : app.signIn(tv: DevicePlatform.isTV),
        ),
        if (app.isSignedIn) SecondaryButton(icon: Icons.logout, label: 'Sign Out', onPressed: app.signOut),
      ]),
    ]);
  }
}
