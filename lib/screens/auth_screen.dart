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
import '../theme/mono_tokens.dart';
import '../utils/navigation_transitions.dart';
import '../widgets/backend_badge.dart';
import 'auth/qr_pair_screen.dart';
import 'settings/add_jellyfin_screen.dart';

/// First-run sign-in, designed as an entrance rather than a menu.
///
/// Three deliberate departures from the layout this fork inherited:
///
///  1. **One column, not two.** Upstream split the screen into a brand block on
///     the left and a stack of full-width buttons on the right — a shape that
///     reads as "a marketing panel next to a form", and which leaves half a
///     desktop window empty. A single centred column of ~400pt keeps the eye on
///     one axis and looks the same at 1280 and 2560 wide.
///  2. **The backend is a choice, not three buttons.** Emby and Jellyfin are the
///     same action with one variable, so they are two equal tiles in one
///     labelled group instead of two stacked bars. The screen now says what
///     kind of decision you are making.
///  3. **QR is an alternative route, not another vendor.** It sits below a rule,
///     phrased as an action ("scan and finish on your phone") rather than a
///     product name, because that is the only thing that distinguishes it.
///
/// Plex is absent on purpose: this screen belongs to an app whose premise is a
/// server you own. Plex remains addable later from [AddConnectionScreen].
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
    final theme = Theme.of(context);
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) => handleBackKeyNavigation(context, event),
      child: Scaffold(
        body: Stack(
          children: [
            // A single low-intensity glow behind the wordmark. Enough to stop
            // the screen reading as an empty black rectangle on a 27" display,
            // weak enough that it never competes with the artwork in the app
            // proper.
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: const Alignment(0, -0.62),
                      radius: 0.9,
                      colors: [
                        theme.colorScheme.primary.withValues(alpha: 0.09),
                        theme.scaffoldBackgroundColor.withValues(alpha: 0),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(28, 32, 28, 32),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 396),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildBrandBlock(theme),
                        const SizedBox(height: 40),
                        _buildBackendChoice(theme),
                        const SizedBox(height: 26),
                        _buildOrRule(theme),
                        const SizedBox(height: 18),
                        _buildQrEntry(theme),
                        if (_errorMessage != null) ...[
                          const SizedBox(height: 20),
                          Text(
                            _errorMessage!,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                          ),
                        ],
                        const SizedBox(height: 28),
                        Text(
                          t.auth.pairLocalOnly,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurface.withValues(alpha: 0.42),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBrandBlock(ThemeData theme) {
    return Column(
      children: [
        Image.asset('assets/mujian.png', width: 72, height: 72),
        const SizedBox(height: 20),
        Text(
          t.app.title,
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700, letterSpacing: 2),
        ),
        const SizedBox(height: 8),
        Text(
          t.auth.tagline,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.52),
            height: 1.5,
          ),
        ),
      ],
    );
  }

  Widget _buildBackendChoice(ThemeData theme) {
    const jellyfinDialect = MediaBrowserDialect.jellyfin;
    const embyDialect = MediaBrowserDialect.emby;
    void connectToJellyfin() => unawaited(_connectToMediaBrowser(jellyfinDialect));
    void connectToEmby() => unawaited(_connectToMediaBrowser(embyDialect));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          t.auth.chooseServer,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.44),
            letterSpacing: 1.2,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 12),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: FocusableButton(
                  autofocus: true,
                  onPressed: connectToEmby,
                  useBackgroundFocus: true,
                  child: _ServerTile(
                    backend: MediaBackend.emby,
                    label: embyDialect.productName,
                    onPressed: connectToEmby,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FocusableButton(
                  onPressed: connectToJellyfin,
                  child: _ServerTile(
                    backend: MediaBackend.jellyfin,
                    label: jellyfinDialect.productName,
                    onPressed: connectToJellyfin,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildOrRule(ThemeData theme) {
    return Row(
      children: [
        Expanded(child: Divider(color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6))),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Text(
            t.auth.or,
            style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurface.withValues(alpha: 0.4)),
          ),
        ),
        Expanded(child: Divider(color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6))),
      ],
    );
  }

  Widget _buildQrEntry(ThemeData theme) {
    void openQrPair() => unawaited(_openQrPair());
    final radius = BorderRadius.circular(maybeTokens(context)?.radiusMd ?? 12);
    return FocusableButton(
      onPressed: openQrPair,
      child: Material(
        // Bordered surface, not bare text: this is a third entry point of the
        // same weight as the two tiles above, and floating text read as a
        // footnote.
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.42),
        // `shape` alone: Material asserts when both shape and borderRadius are
        // supplied, and the border has to come from the shape anyway.
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: theme.colorScheme.onSurface.withValues(alpha: 0.1)),
        ),
        child: InkWell(
          onTap: openQrPair,
          borderRadius: radius,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
            child: Row(
              children: [
                AppIcon(
                  Symbols.qr_code_scanner_rounded,
                  fill: 1,
                  size: 20,
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.86),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        t.auth.pairTitle,
                        style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        t.auth.pairShortHint,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurface.withValues(alpha: 0.44),
                        ),
                      ),
                    ],
                  ),
                ),
                AppIcon(
                  Symbols.chevron_right_rounded,
                  fill: 1,
                  size: 18,
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.3),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One of the two server products, as an equal-weight tile.
///
/// A tile rather than a button because these are alternatives inside one
/// decision — two stacked full-width buttons implied two separate flows.
class _ServerTile extends StatefulWidget {
  const _ServerTile({required this.backend, required this.label, required this.onPressed});

  final MediaBackend backend;
  final String label;
  final VoidCallback onPressed;

  @override
  State<_ServerTile> createState() => _ServerTileState();
}

class _ServerTileState extends State<_ServerTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final radius = BorderRadius.circular(maybeTokens(context)?.radiusLg ?? 20);
    final surface = theme.colorScheme.surfaceContainerHighest.withValues(alpha: _hovered ? 0.9 : 0.55);
    // The tile owns its own tap target: FocusableButton only mediates keyboard
    // and d-pad activation, so a bare container inside it would swallow every
    // mouse click.
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        child: AnimatedContainer(
        duration: maybeTokens(context)?.fast ?? const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        decoration: BoxDecoration(
          color: surface,
          borderRadius: radius,
          border: Border.all(
            color: theme.colorScheme.onSurface.withValues(alpha: _hovered ? 0.22 : 0.1),
          ),
        ),
        padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            BackendBadge(backend: widget.backend, size: 26),
            const SizedBox(height: 10),
            Text(
              widget.label,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
          ],
        ),
        ),
      ),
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
