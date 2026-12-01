import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../connection/connection.dart';
import '../connection/connection_registry.dart';
import '../database/app_database.dart';
import '../exceptions/media_server_exceptions.dart';
import '../focus/focusable_button.dart';
import '../focus/focusable_text_field.dart';
import '../focus/key_event_utils.dart';
import '../i18n/strings.g.dart';
import '../media/media_browser_dialect.dart';
import '../mixins/controller_disposer_mixin.dart';
import '../navigation/profile_session_screen.dart';
import '../profiles/plex_home_service.dart';
import '../profiles/profile.dart';
import '../services/jellyfin_auth_service.dart';
import '../services/jellyfin_endpoint_discovery.dart';
import '../services/jellyfin_lan_discovery_service.dart';
import '../theme/mono_tokens.dart';
import '../utils/app_logger.dart';
import '../utils/navigation_transitions.dart';
import '../widgets/app_icon.dart';
import '../widgets/backend_badge.dart';
import '../widgets/loading_indicator_box.dart';
import 'auth/media_browser_sign_in.dart';
import 'auth/qr_pair_screen.dart';
import 'auth/server_card.dart';
import 'auth/server_sign_in_screen.dart';
import 'settings/async_form_state_mixin.dart';

/// First-run entrance: find the server, then the server asks who you are.
///
/// The design decision that shapes everything here is the order. The screen
/// never asks which *product* someone runs. It lists the places a library
/// could be — servers saved on this device, servers answering on this
/// network, or an address — and each one reports its own product when opened.
/// Someone who typed `192.168.5.4:8096` should not first have to know whether
/// that is Emby or Jellyfin behind it.
///
/// Concretely, in reading order:
///
///  1. **Saved servers first.** A returning user has zero decisions to make;
///     upstream hid these behind settings, so every open started over.
///  2. **What the network answered.** Discovery runs as soon as the screen
///     appears and lists both dialects, product named on the card.
///  3. **An address.** For everything the network could not see — remote,
///     behind a reverse proxy, on a VLAN.
///  4. **QR pairing**, below a rule, for the device whose keyboard is worst.
///
/// Plex is absent on purpose: this screen belongs to an app whose premise is
/// a server you own. Plex remains addable later from [AddConnectionScreen].
class AuthScreen extends StatefulWidget {
  const AuthScreen({
    super.key,
    this.initialErrorMessage,
    this.databaseRecoveryRequired = false,
    this.initializeServices = true,
    @visibleForTesting this.discoveryFactory,
    @visibleForTesting this.authServiceFactory,
  });

  final String? initialErrorMessage;
  final bool databaseRecoveryRequired;

  /// Retained for call-site compatibility only. The screen no longer creates an
  /// eager Plex auth service, so nothing reads this.
  final bool initializeServices;

  /// Replaces the UDP broadcast in tests. Returns every server on the network,
  /// already merged across dialects.
  @visibleForTesting
  final Future<List<DiscoveredJellyfinServer>> Function()? discoveryFactory;

  /// Replaces the real client identity when probing a typed address.
  final FutureOr<JellyfinConnectionAuthService> Function(MediaBrowserDialect dialect)? authServiceFactory;

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

/// One server this device already has an account on. Several people on the
/// same server are one row, not several: the row means "this place", and the
/// people are chosen on the next screen.
class _SavedServer {
  final String name;
  final String address;
  final MediaBrowserDialect dialect;
  final int accounts;

  const _SavedServer({required this.name, required this.address, required this.dialect, required this.accounts});
}

class _AuthScreenState extends State<AuthScreen> with AsyncFormStateMixin, ControllerDisposerMixin {
  late final _urlController = createTextEditingController();
  final _urlFocus = FocusNode(debugLabel: 'Auth:Address');

  String? _recoveryMessage;
  Future<void>? _recoveryAcknowledgement;
  bool _recoveryAcknowledged = false;

  List<_SavedServer> _saved = const [];
  List<DiscoveredJellyfinServer> _found = const [];
  bool _discovering = true;
  int _discoveryAttempt = 0;

  @override
  void initState() {
    super.initState();
    _recoveryMessage = widget.initialErrorMessage;
    unawaited(_loadSavedServers());
    unawaited(_discover());
  }

  @override
  void dispose() {
    _urlFocus.dispose();
    super.dispose();
  }

  Future<void> _loadSavedServers() async {
    List<Connection> connections;
    try {
      connections = await context.read<ConnectionRegistry>().list();
    } on ProviderNotFoundException {
      return;
    } catch (e, st) {
      appLogger.w('Could not read saved servers', error: e, stackTrace: st);
      return;
    }
    if (!mounted) return;
    final grouped = <String, List<JellyfinConnection>>{};
    for (final connection in connections.whereType<JellyfinConnection>()) {
      grouped.putIfAbsent(connection.serverMachineId, () => []).add(connection);
    }
    final saved = [
      for (final group in grouped.values)
        _SavedServer(
          name: group.first.serverName,
          address: group.first.baseUrl,
          dialect: group.first.dialect,
          accounts: group.length,
        ),
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    setState(() => _saved = saved);
    // A server that is already saved is not "found" — showing it twice would
    // make one place look like two.
    setState(() {
      final savedIds = grouped.keys.toSet();
      _found = [
        for (final s in _found)
          if (!savedIds.contains(s.id)) s,
      ];
    });
  }

  Future<void> _discover() async {
    final attempt = ++_discoveryAttempt;
    try {
      final factory = widget.discoveryFactory;
      final found = factory != null
          ? await factory()
          : await Future.wait([
              for (final dialect in MediaBrowserDialect.values)
                JellyfinLanDiscoveryService().discover(
                  dialect: dialect,
                  responseWindow: const Duration(milliseconds: 1300),
                ),
            ]).then((lists) => lists.expand((list) => list));
      if (!mounted || attempt != _discoveryAttempt) return;
      setState(() {
        _discovering = false;
        _found = JellyfinLanDiscoveryService.sortDiscoveredServers(found);
      });
      await _dropAlreadySaved();
    } catch (e, st) {
      appLogger.w('LAN discovery failed', error: e, stackTrace: st);
      if (!mounted || attempt != _discoveryAttempt) return;
      setState(() => _discovering = false);
    }
  }

  Future<void> _dropAlreadySaved() async {
    List<Connection> connections;
    try {
      connections = await context.read<ConnectionRegistry>().list();
    } on ProviderNotFoundException {
      return;
    } catch (_) {
      return;
    }
    if (!mounted) return;
    final savedIds = connections.whereType<JellyfinConnection>().map((c) => c.serverMachineId).toSet();
    setState(
      () => _found = [
        for (final s in _found)
          if (!savedIds.contains(s.id)) s,
      ],
    );
  }

  Future<bool> _prepareDatabaseRecoveryForSignIn() async {
    if (!widget.databaseRecoveryRequired || _recoveryAcknowledged) return true;
    final acknowledgement = _recoveryAcknowledgement ??= context
        .read<AppDatabase>()
        .acknowledgeTvosDatabaseRecoveryRequired();
    try {
      await acknowledgement;
      _recoveryAcknowledged = true;
      if (mounted) setState(() => _recoveryMessage = null);
      return mounted;
    } catch (_) {
      _recoveryAcknowledgement = null;
      if (mounted) setState(() => _recoveryMessage = t.auth.localDataRecoveryRequired);
      return false;
    }
  }

  /// Opens a server the device already knows, or one the network announced.
  /// Neither needs a probe here: the next screen confirms the server is up
  /// as part of loading its users.
  Future<void> _openServer({
    required String address,
    required MediaBrowserDialect dialect,
    JellyfinEndpointRaceResult? endpoint,
  }) async {
    if (!await _prepareDatabaseRecoveryForSignIn()) return;
    if (!mounted) return;
    final signedIn = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ServerSignInScreen(
          address: address,
          dialect: dialect,
          endpoint: endpoint,
          authServiceFactory: widget.authServiceFactory,
        ),
      ),
    );
    if (!mounted || signedIn != true) return;
    _enterSession();
  }

  /// Probes a typed address and opens it. The probe is what tells an Emby
  /// address from a Jellyfin one, so it happens before the next screen rather
  /// than being left for the user to declare.
  Future<void> _connectToAddress() async {
    final candidates = JellyfinEndpointDiscovery.buildUserInputCandidates(
      JellyfinEndpointDiscovery.parseUserEnteredUrls(_urlController.text),
      dialect: MediaBrowserDialect.jellyfin,
    );
    if (candidates.probeBaseUrls.isEmpty) {
      setErrorText(t.addServer.required);
      return;
    }
    await runAsync<void>(
      () async {
        final auth = await _buildAuthService();
        final endpoint = await auth.raceEndpoints(
          candidates.probeBaseUrls,
          baseUrlsToPersist: candidates.explicitBaseUrls,
          baseUrlValidationGroups: candidates.validationBaseUrlGroups,
        );
        if (!mounted) return;
        setErrorText(null);
        await _openServer(
          address: endpoint.activeBaseUrl,
          dialect: endpoint.serverInfo.dialect ?? MediaBrowserDialect.jellyfin,
          endpoint: endpoint,
        );
      },
      errorMapper: (e) =>
          e is MediaServerUrlException ? e.display ?? e.message : t.addServer.couldNotReachServer(error: e.toString()),
    );
  }

  Future<JellyfinConnectionAuthService> _buildAuthService() async {
    final factory = widget.authServiceFactory;
    if (factory != null) return await factory(MediaBrowserDialect.jellyfin);
    return buildMediaBrowserAuthService(MediaBrowserDialect.jellyfin);
  }

  Future<void> _openQrPair() async {
    if (!await _prepareDatabaseRecoveryForSignIn()) return;
    if (!mounted) return;
    final paired = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => const QrPairScreen()));
    if (!mounted || paired != true) return;
    _enterSession();
  }

  /// The connection is already persisted by the time any flow returns true;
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
            // weak enough that it never competes with the content below it.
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
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: .stretch,
                      children: [
                        _buildBrandBlock(theme),
                        if (_recoveryMessage != null) ...[
                          const SizedBox(height: 20),
                          Text(
                            _recoveryMessage!,
                            textAlign: .center,
                            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                          ),
                        ],
                        const SizedBox(height: 32),
                        if (_saved.isNotEmpty) ...[
                          _buildSectionLabel(theme, t.auth.savedServers),
                          ..._buildSavedList(theme),
                          const SizedBox(height: 24),
                        ],
                        ..._buildFoundSection(theme),
                        _buildSectionLabel(theme, t.auth.enterAddress),
                        _buildAddressField(theme),
                        ...buildInlineError(theme, center: true),
                        const SizedBox(height: 22),
                        _buildOrRule(theme),
                        const SizedBox(height: 14),
                        _buildQrEntry(theme),
                        const SizedBox(height: 18),
                        Text(
                          t.auth.pairLocalOnly,
                          textAlign: .center,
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
        Image.asset('assets/mujian.png', width: 64, height: 64),
        const SizedBox(height: 16),
        Text(
          t.app.title,
          textAlign: .center,
          style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700, letterSpacing: 2),
        ),
        const SizedBox(height: 8),
        Text(
          t.auth.tagline,
          textAlign: .center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.52),
            height: 1.5,
          ),
        ),
      ],
    );
  }

  Widget _buildSectionLabel(ThemeData theme, String text) {
    return Padding(
      padding: const EdgeInsets.only(left: 2, bottom: 10),
      child: Text(
        text,
        style: theme.textTheme.labelMedium?.copyWith(
          color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
          letterSpacing: 1.0,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  List<Widget> _buildSavedList(ThemeData theme) {
    return [
      for (final (index, server) in _saved.indexed) ...[
        if (index > 0) const SizedBox(height: 8),
        ServerCard(
          key: ValueKey('auth-saved-${server.address}'),
          name: server.name,
          detail: _serverDetail(server.dialect, server.address, accounts: server.accounts),
          leading: BackendBadge(backend: server.dialect.backend, size: 22),
          onTap: busy ? null : () => unawaited(_openServer(address: server.address, dialect: server.dialect)),
        ),
      ],
    ];
  }

  /// Nothing while the network is silent for the first moment is worse than a
  /// one-line "still looking" that goes away on its own; a found list replaces
  /// it, and an empty answer removes it without ever having asked for input.
  List<Widget> _buildFoundSection(ThemeData theme) {
    if (_found.isEmpty) {
      if (!_discovering) return const [];
      return [
        Padding(
          padding: const EdgeInsets.only(bottom: 18),
          child: Row(
            children: [
              const LoadingIndicatorBox(size: 14),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  t.auth.searchingLan,
                  maxLines: 2,
                  overflow: .ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurface.withValues(alpha: 0.5)),
                ),
              ),
            ],
          ),
        ),
      ];
    }
    final twoColumns = MediaQuery.sizeOf(context).width >= 560;
    final cards = [
      for (final server in _found)
        ServerCard(
          key: ValueKey('auth-found-${server.id}'),
          name: server.name,
          detail: _serverDetail(server.dialect, server.address),
          leading: BackendBadge(backend: server.dialect.backend, size: 22),
          onTap: busy ? null : () => unawaited(_openServer(address: server.address, dialect: server.dialect)),
        ),
    ];
    return [
      _buildSectionLabel(theme, t.auth.foundOnLan),
      if (twoColumns)
        Row(
          crossAxisAlignment: .start,
          children: [
            for (final (i, card) in cards.indexed) ...[if (i > 0) const SizedBox(width: 8), Expanded(child: card)],
          ],
        )
      else
        Column(
          crossAxisAlignment: .stretch,
          children: [
            for (final (i, c) in cards.indexed) ...[if (i > 0) const SizedBox(height: 8), c],
          ],
        ),
      const SizedBox(height: 24),
    ];
  }

  String _serverDetail(MediaBrowserDialect dialect, String address, {int? accounts}) {
    final host = Uri.tryParse(address)?.host ?? address;
    final product = dialect.productName;
    if (accounts == null) return '$product · $host';
    return '$product · $host · ${t.auth.accountsCount(count: accounts)}';
  }

  Widget _buildAddressField(ThemeData theme) {
    return FocusableTextFormField(
      controller: _urlController,
      focusNode: _urlFocus,
      autofocus: true,
      keyboardType: TextInputType.url,
      autocorrect: false,
      enableSuggestions: false,
      enabled: !busy,
      textInputAction: TextInputAction.go,
      onFieldSubmitted: busy ? null : (_) => _connectToAddress(),
      decoration: InputDecoration(
        hintText: t.auth.addressHint,
        prefixIcon: const AppIcon(Symbols.link_rounded, fill: 1),
        suffixIcon: FocusableButton(
          useBackgroundFocus: true,
          onPressed: busy ? null : _connectToAddress,
          child: Padding(
            padding: const EdgeInsets.only(right: 6),
            child: FilledButton(
              onPressed: busy ? null : _connectToAddress,
              child: busy ? const LoadingIndicatorBox() : Text(t.common.connect),
            ),
          ),
        ),
      ),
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
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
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
                    crossAxisAlignment: .start,
                    mainAxisSize: .min,
                    children: [
                      Text(t.auth.pairTitle, style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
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
