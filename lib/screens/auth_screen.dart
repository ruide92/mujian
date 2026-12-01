import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:plezy/widgets/app_icon.dart';
import 'package:provider/provider.dart';

import '../connection/connection.dart';
import '../database/app_database.dart';
import '../focus/focusable_button.dart';
import '../focus/key_event_utils.dart';
import '../i18n/strings.g.dart';
import '../media/media_backend.dart';
import '../media/media_browser_dialect.dart';
import '../navigation/profile_session_screen.dart';
import '../profiles/plex_home_service.dart';
import '../profiles/profile.dart';
import '../utils/navigation_transitions.dart';
import '../utils/platform_detector.dart';
import '../widgets/backend_badge.dart';
import 'auth/qr_pair_screen.dart';
import 'settings/add_jellyfin_screen.dart';

/// First-run sign-in for a self-hosted library.
///
/// 幕间 is a fork for Emby/Jellyfin. Plex sign-in is gone from this screen —
/// leading with a proprietary-account flow on the entry point of an app whose
/// whole premise is "your own server, no landlord" was the single loudest wrong
/// signal in the upstream layout. Plex remains available as an additional
/// connection from [AddConnectionScreen] once a profile exists.
///
/// The three entry points are the three ways to get a library in:
///   - Emby / Jellyfin: type the address here.
///   - 扫码登录: show a QR, type the address on the phone instead. Same
///     authentication, same result — it exists because typing a long URL and
///     password with a TV remote (or on a laptop that isn't the device you hold)
///     is the worst part of setting up a media client.
class AuthScreen extends StatefulWidget {
  const AuthScreen({
    super.key,
    this.initialErrorMessage,
    this.databaseRecoveryRequired = false,
    this.initializeServices = true,
  });

  final String? initialErrorMessage;
  final bool databaseRecoveryRequired;

  /// Retained for call-site compatibility only. The screen no longer creates an
  /// eager Plex auth service, so nothing reads this.
  final bool initializeServices;

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  String? _errorMessage;
  Future<void>? _recoveryAcknowledgement;
  bool _recoveryAcknowledged = false;

  @override
  void initState() {
    super.initState();
    _errorMessage = widget.initialErrorMessage;
  }

  Future<bool> _prepareDatabaseRecoveryForSignIn() async {
    if (!widget.databaseRecoveryRequired || _recoveryAcknowledged) return true;
    final acknowledgement = _recoveryAcknowledgement ??= context
        .read<AppDatabase>()
        .acknowledgeTvosDatabaseRecoveryRequired();
    try {
      await acknowledgement;
      _recoveryAcknowledged = true;
      if (mounted) setState(() => _errorMessage = null);
      return mounted;
    } catch (_) {
      _recoveryAcknowledgement = null;
      if (mounted) setState(() => _errorMessage = t.auth.localDataRecoveryRequired);
      return false;
    }
  }

  Future<void> _connectToMediaBrowser(MediaBrowserDialect dialect) async {
    if (!await _prepareDatabaseRecoveryForSignIn()) return;
    if (!mounted) return;
    final added = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => AddJellyfinScreen(dialect: dialect)),
    );
    if (!mounted || added != true) return;
    _enterSession();
  }

  Future<void> _openQrPair() async {
    if (!await _prepareDatabaseRecoveryForSignIn()) return;
    if (!mounted) return;
    final paired = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => const QrPairScreen()));
    if (!mounted || paired != true) return;
    _enterSession();
  }

  /// The connection is already persisted by the time either flow returns true;
  /// [ProfileSessionScreen] reads the active client from the server provider.
  void _enterSession() {
    unawaited(Navigator.pushReplacement(context, fadeRoute(const ProfileSessionScreen())));
  }

  @override
  Widget build(BuildContext context) {
    // Use two-column layout on desktop, single column on mobile
    final isDesktop = MediaQuery.sizeOf(context).width > 700;

    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) => handleBackKeyNavigation(context, event),
      child: Scaffold(
        body: Center(
          child: Container(
            constraints: BoxConstraints(maxWidth: isDesktop ? 800 : 400),
            padding: .fromLTRB(24, 24, 24, 24 + MediaQuery.paddingOf(context).bottom),
            child: isDesktop
                ? Row(
                    crossAxisAlignment: .center,
                    children: [
                      Expanded(
                        child: Column(
                          mainAxisAlignment: .center,
                          crossAxisAlignment: .center,
                          children: [
                            Image.asset('assets/mujian.png', width: 120, height: 120),
                            const SizedBox(height: 24),
                            Text(
                              t.app.title,
                              style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: .bold),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              t.auth.tagline,
                              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.55),
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 48),
                      Expanded(
                        child: Center(
                          child: SingleChildScrollView(
                            child: Column(
                              mainAxisSize: .min,
                              crossAxisAlignment: .stretch,
                              children: [_buildAuthBody()],
                            ),
                          ),
                        ),
                      ),
                    ],
                  )
                : SingleChildScrollView(
                    child: Column(
                      mainAxisSize: .min,
                      crossAxisAlignment: .stretch,
                      children: [
                        Image.asset('assets/mujian.png', width: 120, height: 120),
                        const SizedBox(height: 24),
                        Text(
                          t.app.title,
                          style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: .bold),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          t.auth.tagline,
                          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.55),
                          ),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 40),
                        _buildAuthBody(),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildAuthBody() => _buildInitialButtons(context, PlatformDetector.isTV());

  Widget _buildInitialButtons(BuildContext context, bool isTV) {
    const jellyfinDialect = MediaBrowserDialect.jellyfin;
    const embyDialect = MediaBrowserDialect.emby;
    void connectToJellyfin() => unawaited(_connectToMediaBrowser(jellyfinDialect));
    void connectToEmby() => unawaited(_connectToMediaBrowser(embyDialect));
    void openQrPair() => unawaited(_openQrPair());
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: .min,
      crossAxisAlignment: .stretch,
      children: [
        FocusableButton(
          autofocus: true,
          onPressed: connectToEmby,
          useBackgroundFocus: true,
          child: ElevatedButton.icon(
            onPressed: connectToEmby,
            style: ElevatedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16)),
            icon: const BackendBadge(backend: MediaBackend.emby, size: 18),
            label: Text(t.auth.connectToMediaBrowser(product: embyDialect.productName)),
          ),
        ),
        const SizedBox(height: 12),
        FocusableButton(
          onPressed: connectToJellyfin,
          child: OutlinedButton.icon(
            onPressed: connectToJellyfin,
            style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16)),
            icon: const BackendBadge(backend: MediaBackend.jellyfin, size: 18),
            label: Text(t.auth.connectToMediaBrowser(product: jellyfinDialect.productName)),
          ),
        ),
        const SizedBox(height: 24),
        Row(
          children: [
            Expanded(child: Divider(color: theme.colorScheme.outlineVariant)),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                t.auth.or,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurface.withValues(alpha: 0.6)),
              ),
            ),
            Expanded(child: Divider(color: theme.colorScheme.outlineVariant)),
          ],
        ),
        const SizedBox(height: 12),
        // QR pairing on every platform, not just TV. Multi-device login is the
        // normal case, and the phone is always the better keyboard.
        FocusableButton(
          onPressed: openQrPair,
          child: OutlinedButton.icon(
            onPressed: openQrPair,
            style: OutlinedButton.styleFrom(
              padding: EdgeInsets.symmetric(vertical: isTV ? 16 : 14),
              foregroundColor: theme.colorScheme.onSurface.withValues(alpha: 0.86),
            ),
            icon: const AppIcon(Symbols.qr_code_scanner_rounded, fill: 1, size: 18),
            label: Text(t.auth.pairTitle),
          ),
        ),
        if (_errorMessage != null) ...[
          const SizedBox(height: 16),
          Text(_errorMessage!, style: TextStyle(color: theme.colorScheme.error), textAlign: TextAlign.center),
        ],
      ],
    );
  }
}

@visibleForTesting
/// The profile to auto-select after a Plex Home sign-in: the account's only
/// Plex Home user, unless it is PIN-protected. A bare activation skips the PIN
/// check the picker performs, and the first bind of the session may reuse a
/// cached user token — after an in-app logout, the one the previous session
/// minted — so a protected user must be picked (and its PIN entered)
/// explicitly.
///
/// Retained for the add-a-Plex-connection flow ([AddConnectionScreen]) now that
/// the first-run screen no longer offers Plex.
Profile? initialPlexHomeProfileFromCache(PlexHomeService plexHome, PlexAccountConnection accountConn) {
  final users = plexHome.current[accountConn.id];
  if (users == null || users.length != 1 || users.single.protected) return null;
  return Profile.virtualPlexHome(connectionId: accountConn.id, homeUser: users.single);
}

@visibleForTesting
bool shouldPromptForInitialProfileSelection({
  required Profile? activeProfile,
  required bool hasProfiles,
  required bool accountHasHomeUsers,
  required bool requireProfileSelectionOnOpen,
}) {
  return requireProfileSelectionOnOpen || (activeProfile == null && (hasProfiles || accountHasHomeUsers));
}
