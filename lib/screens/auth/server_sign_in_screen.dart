import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../connection/connection.dart';
import '../../exceptions/media_server_exceptions.dart';
import '../../focus/card_focus_scope.dart';
import '../../focus/focusable_wrapper.dart';
import '../../i18n/strings.g.dart';
import '../../media/media_browser_dialect.dart';
import '../../mixins/controller_disposer_mixin.dart';
import '../../profiles/profile.dart';
import '../../services/jellyfin_auth_service.dart';
import '../../services/jellyfin_endpoint_discovery.dart';
import '../../services/storage_service.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/app_logger.dart';
import '../../utils/initials_palette.dart';
import '../../utils/media_image_helper.dart';
import '../../utils/platform_detector.dart';
import '../../widgets/app_icon.dart';
import '../../widgets/backend_badge.dart';
import '../../widgets/loading_indicator_box.dart';
import '../../widgets/quick_connect_code_panel.dart';
import '../settings/async_form_state_mixin.dart';
import '../settings/quick_connect_flow_mixin.dart';
import 'media_browser_sign_in.dart';

/// Sign-in to one known server, designed around "who" rather than "what are
/// your credentials".
///
/// The server is already chosen by the time this screen opens, so the first
/// thing on it is the list of people the server publishes: tap a picture to
/// walk in. A password is asked only for the accounts that have one, and only
/// after they are picked. Username + password is still there — as "other
/// user", not as the front door — because hidden and remote accounts need it.
///
/// Quick Connect sits beside the people on a wide window and under them on a
/// phone; it is offered only when the server has it switched on. On a TV it
/// starts by itself, for the same reason the settings form does: typing with a
/// remote is the worst path, so it is never the first one offered.
class ServerSignInScreen extends StatefulWidget {
  /// The server to open. A full URL from discovery or a saved connection, or
  /// whatever the user typed — the same probe sorts out both.
  final String address;

  /// Best guess at the product before probing. The screen trusts the server's
  /// own answer over this.
  final MediaBrowserDialect dialect;

  /// Already-probed endpoint, when the caller had to probe to get here. Skips
  /// the round trip a second time.
  final JellyfinEndpointRaceResult? endpoint;

  final Profile? targetProfile;

  /// Replaces the real client identity in tests.
  final FutureOr<JellyfinConnectionAuthService> Function(MediaBrowserDialect dialect)? authServiceFactory;

  /// Replaces the default "pop with true" on success. The first-run flow uses
  /// it to swap the whole entrance for the session instead of unwinding.
  final VoidCallback? onSignedIn;

  const ServerSignInScreen({
    super.key,
    required this.address,
    this.dialect = MediaBrowserDialect.jellyfin,
    this.endpoint,
    this.targetProfile,
    this.authServiceFactory,
    this.onSignedIn,
  });

  @override
  State<ServerSignInScreen> createState() => _ServerSignInScreenState();
}

class _ServerSignInScreenState extends State<ServerSignInScreen>
    with AsyncFormStateMixin, QuickConnectFlowMixin, ControllerDisposerMixin {
  late final _passwordController = createTextEditingController();
  late final _usernameController = createTextEditingController();
  final _passwordFocus = FocusNode(debugLabel: 'ServerSignIn:Password');
  final _usernameFocus = FocusNode(debugLabel: 'ServerSignIn:Username');
  final _cancelQuickConnectFocus = FocusNode(debugLabel: 'ServerSignIn:CancelQuickConnect');
  final _formKey = GlobalKey<FormState>();

  JellyfinEndpointRaceResult? _endpoint;
  JellyfinServerInfo? _serverInfo;
  late MediaBrowserDialect _dialect;
  List<PublicServerUser> _users = const [];

  /// `null` from the server means "could not ask", which is worth a sentence;
  /// an empty list is a server that publishes nobody and needs no explanation.
  bool _usersUnavailable = false;
  bool _quickConnectEnabled = false;
  bool _loaded = false;
  bool _manualEntry = false;

  /// The password-protected user whose password is being asked for.
  PublicServerUser? _pendingUser;

  @override
  void initState() {
    super.initState();
    _dialect = widget.dialect;
    unawaited(_load());
  }

  @override
  void dispose() {
    endQuickConnectFlow();
    _passwordFocus.dispose();
    _usernameFocus.dispose();
    _cancelQuickConnectFocus.dispose();
    super.dispose();
  }

  Future<JellyfinConnectionAuthService> _buildAuthService(MediaBrowserDialect dialect) {
    final factory = widget.authServiceFactory;
    if (factory != null) return Future.value(factory(dialect));
    return buildMediaBrowserAuthService(dialect);
  }

  Future<void> _load() async {
    final preProbed = widget.endpoint;
    final autoStart = await runAsync<bool>(() async {
      final probeDialect = _dialect;
      final prober = await _buildAuthService(probeDialect);
      final endpoint =
          preProbed ??
          await prober.raceEndpoints(
            JellyfinEndpointDiscovery.buildUserInputCandidates(
              JellyfinEndpointDiscovery.parseUserEnteredUrls(widget.address),
              dialect: probeDialect,
            ).probeBaseUrls,
          );
      final dialect = endpoint.serverInfo.dialect ?? probeDialect;
      final auth = dialect == probeDialect ? prober : await _buildAuthService(dialect);
      final results = await Future.wait<Object?>([
        auth.listPublicUsers(endpoint.activeBaseUrl),
        auth.isQuickConnectEnabled(endpoint.activeBaseUrl),
      ]);
      if (!mounted) return false;
      final users = results[0] as List<PublicServerUser>?;
      final quickConnect = results[1] == true;
      setState(() {
        _endpoint = endpoint;
        _serverInfo = endpoint.serverInfo;
        _dialect = dialect;
        _users = users ?? const [];
        _usersUnavailable = users == null;
        _quickConnectEnabled = quickConnect;
        _loaded = true;
        _manualEntry = users == null || users.isEmpty;
      });
      return quickConnect && PlatformDetector.isTV();
    }, errorMapper: _describeError);
    // Sequenced after the load's runAsync so busy holds straight through
    // /QuickConnect/Initiate — same ordering the settings form needs.
    if (autoStart == true && mounted) await _startQuickConnect();
  }

  String _describeError(Object e) {
    if (e is MediaServerUrlException) return e.display ?? e.message;
    if (e is MediaServerAuthException) return e.display ?? e.message;
    appLogger.e('Could not open server', error: e);
    return t.addServer.couldNotReachServer(error: e.toString());
  }

  void _pickUser(PublicServerUser user) {
    if (busy) return;
    if (!user.hasPassword) {
      unawaited(_signIn(username: user.name, password: ''));
      return;
    }
    setState(() => _pendingUser = user);
    requestFocusAfterFrame(_passwordFocus);
  }

  Future<void> _submitPassword() async {
    final user = _pendingUser;
    if (user == null) return;
    await _signIn(username: user.name, password: _passwordController.text);
  }

  Future<void> _submitManual() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    await _signIn(username: _usernameController.text.trim(), password: _passwordController.text);
  }

  Future<void> _signIn({required String username, required String password}) async {
    final info = _serverInfo;
    final endpoint = _endpoint;
    if (info == null || endpoint == null) return;
    await runAsync<void>(() async {
      final auth = await _buildAuthService(_dialect);
      final storage = await StorageService.getInstance();
      final deviceId = await storage.getOrCreateClientIdentifier();
      final connection = await auth.authenticateByName(
        baseUrl: endpoint.activeBaseUrl,
        baseUrls: endpoint.baseUrls,
        username: username,
        password: password,
        deviceId: deviceId,
        serverInfo: info,
      );
      if (!mounted) return;
      await _finish(connection);
    }, errorMapper: _describeError);
  }

  Future<void> _startQuickConnect() async {
    final info = _serverInfo;
    final endpoint = _endpoint;
    if (info == null || endpoint == null) return;
    if (!_dialect.supportsQuickConnect) return;
    final attemptId = beginQuickConnectAttempt();
    await runAsync<void>(
      () async {
        final auth = await _buildAuthService(_dialect);
        final storage = await StorageService.getInstance();
        final deviceId = await storage.getOrCreateClientIdentifier();

        final initiation = await auth.initiateQuickConnect(baseUrl: endpoint.activeBaseUrl, deviceId: deviceId);
        if (!isCurrentQuickConnectAttempt(attemptId)) return;
        showQuickConnectCode(initiation.code);
        requestFocusAfterFrame(_cancelQuickConnectFocus);
        setBusy(false);

        final connection = await auth.authenticateByQuickConnect(
          baseUrl: endpoint.activeBaseUrl,
          baseUrls: endpoint.baseUrls,
          secret: initiation.secret,
          deviceId: deviceId,
          serverInfo: info,
          shouldCancel: () => quickConnectAborted(attemptId),
        );

        if (!isCurrentQuickConnectAttempt(attemptId)) return;
        if (connection == null) {
          hideQuickConnectCode();
          if (!quickConnectCancelled) setErrorText(t.auth.quickConnectExpired);
          return;
        }
        await _finish(connection);
      },
      errorMapper: (e) {
        if (e is MediaServerAuthException) return e.display ?? e.message;
        appLogger.e('Quick Connect failed', error: e);
        return t.addServer.quickConnectFailed(error: e.toString());
      },
      shouldApplyState: () => isCurrentQuickConnectAttempt(attemptId),
    );
    if (isCurrentQuickConnectAttempt(attemptId) && errorText != null && quickConnectCode != null) {
      hideQuickConnectCode();
    }
  }

  Future<void> _finish(JellyfinConnection connection) async {
    if (!mounted) return;
    final bound = await bindMediaBrowserConnection(
      context: context,
      connection: connection,
      targetProfile: widget.targetProfile,
      onError: setErrorText,
    );
    if (!bound || !mounted) return;
    final onSignedIn = widget.onSignedIn;
    if (onSignedIn != null) {
      onSignedIn();
    } else {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Stack(
          children: [
            Positioned(
              top: 4,
              left: 4,
              child: BackButton(onPressed: busy ? null : () => Navigator.of(context).maybePop()),
            ),
            Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: AnimatedSize(
                    duration: maybeTokens(context)?.normal ?? const Duration(milliseconds: 180),
                    alignment: Alignment.topCenter,
                    child: _buildBody(),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    final theme = Theme.of(context);
    final info = _serverInfo;
    return Column(
      crossAxisAlignment: .stretch,
      mainAxisSize: .min,
      children: [
        _buildServerHeader(theme),
        const SizedBox(height: 24),
        if (!_loaded)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 48),
            child: Column(
              children: [
                const LoadingIndicatorBox(size: 22),
                const SizedBox(height: 14),
                Text(
                  t.common.connectingToServers,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                  ),
                ),
              ],
            ),
          )
        else ...[
          if (info != null) ..._buildChoices(theme),
          ...buildInlineError(theme),
        ],
      ],
    );
  }

  Widget _buildServerHeader(ThemeData theme) {
    return Row(
      children: [
        BackendBadge(backend: _dialect.backend, size: 22),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: .start,
            mainAxisSize: .min,
            children: [
              Text(
                _serverInfo?.serverName ?? widget.address,
                maxLines: 1,
                overflow: .ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
              if (_serverInfo case final info?) ...[
                const SizedBox(height: 2),
                Text(
                  '${_dialect.productName} ${info.version}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
                  ),
                ),
              ],
            ],
          ),
        ),
        TextButton(onPressed: busy ? null : () => Navigator.of(context).maybePop(), child: Text(t.auth.changeServer)),
      ],
    );
  }

  /// Four equal slots across at most 112pt each, never fewer than three.
  int _columnsFor(double width) => (width / 112).floor().clamp(3, 4);

  List<Widget> _buildChoices(ThemeData theme) {
    if (quickConnectCode != null) {
      // The panel is the whole screen while a code is live: there is one
      // thing to do (approve it elsewhere) and one way out (cancel).
      return [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: QuickConnectCodePanel(
            code: quickConnectCode!,
            cancelFocusNode: _cancelQuickConnectFocus,
            onCancel: cancelQuickConnect,
          ),
        ),
      ];
    }

    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 720;
    final people = [
      _buildHeading(theme),
      const SizedBox(height: 18),
      if (_pendingUser != null) ...[_buildPasswordPanel(theme), const SizedBox(height: 20)],
      if (_manualEntry && _pendingUser == null)
        _buildManualForm(theme)
      else
        _buildUserGrid(theme, columns: _columnsFor(wide ? width - 48 - 288 : width - 48)),
      if (_manualEntry && _users.isNotEmpty)
        Align(
          alignment: .centerLeft,
          child: TextButton(
            onPressed: busy ? null : () => setState(() => _manualEntry = false),
            child: Text(t.auth.backToUsers),
          ),
        ),
    ];

    // No Quick Connect on this server: one column, centred, no empty side.
    if (!_quickConnectEnabled) {
      return [
        Align(
          alignment: .topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(children: people),
          ),
        ),
      ];
    }

    if (!wide) {
      return [...people, const SizedBox(height: 20), _buildQuickConnectEntry(theme)];
    }

    return [
      Row(
        crossAxisAlignment: .start,
        children: [
          Expanded(
            child: Column(crossAxisAlignment: .stretch, children: people),
          ),
          const SizedBox(width: 24),
          SizedBox(width: 264, child: _buildQuickConnectEntry(theme)),
        ],
      ),
    ];
  }

  Widget _buildHeading(ThemeData theme) {
    return Column(
      crossAxisAlignment: .start,
      children: [
        Text(
          _manualEntry && _pendingUser == null && _users.isEmpty ? t.addServer.signIn : t.auth.whoIsWatching,
          style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
        ),
        if (!_manualEntry || _pendingUser != null) ...[
          const SizedBox(height: 4),
          Text(
            t.auth.tapAvatarHint,
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurface.withValues(alpha: 0.55)),
          ),
        ],
      ],
    );
  }

  Widget _buildUserGrid(ThemeData theme, {required int columns}) {
    final tiles = <Widget>[
      for (final user in _users)
        _UserTile(user: user, baseUrl: _endpoint!.activeBaseUrl, onTap: busy ? null : () => _pickUser(user)),
      _OtherUserTile(onTap: busy ? null : () => setState(() => _manualEntry = true)),
    ];
    return GridView.count(
      crossAxisCount: columns,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 8,
      crossAxisSpacing: 8,
      childAspectRatio: 0.74,
      children: tiles,
    );
  }

  Widget _buildPasswordPanel(ThemeData theme) {
    final user = _pendingUser!;
    final radius = BorderRadius.circular(maybeTokens(context)?.radiusLg ?? 16);
    return Container(
      key: const ValueKey('server-sign-in-password'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: radius,
        border: Border.all(color: theme.colorScheme.onSurface.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: .stretch,
        children: [
          Row(
            children: [
              _Avatar(
                name: user.name,
                imageUrl: publicUserAvatarUrl(
                  baseUrl: _endpoint!.activeBaseUrl,
                  userId: user.id,
                  tag: user.primaryImageTag,
                ),
                size: 36,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  t.auth.passwordFor(user: user.name),
                  style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              TextButton(
                onPressed: busy ? null : () => setState(() => _pendingUser = null),
                child: Text(t.auth.useAnotherUser),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('server-sign-in-password-field'),
            controller: _passwordController,
            focusNode: _passwordFocus,
            obscureText: true,
            enabled: !busy,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.done,
            onSubmitted: busy ? null : (_) => _submitPassword(),
            decoration: InputDecoration(
              labelText: t.addServer.password,
              prefixIcon: const AppIcon(Symbols.lock_rounded, fill: 1),
            ),
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            key: const ValueKey('server-sign-in-password-submit'),
            onPressed: busy ? null : _submitPassword,
            icon: busy ? const LoadingIndicatorBox() : const AppIcon(Symbols.login_rounded, fill: 1),
            label: Text(t.addServer.signIn),
          ),
        ],
      ),
    );
  }

  Widget _buildManualForm(ThemeData theme) {
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: .stretch,
        children: [
          if (_usersUnavailable) ...[
            Text(
              t.auth.usersUnavailable,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurface.withValues(alpha: 0.6)),
            ),
            const SizedBox(height: 14),
          ],
          TextField(
            key: const ValueKey('server-sign-in-username'),
            controller: _usernameController,
            focusNode: _usernameFocus,
            enabled: !busy,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.next,
            onSubmitted: busy ? null : (_) => _passwordFocus.requestFocus(),
            decoration: InputDecoration(
              labelText: t.addServer.username,
              prefixIcon: const AppIcon(Symbols.person_rounded, fill: 1),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('server-sign-in-password-field'),
            controller: _passwordController,
            focusNode: _passwordFocus,
            obscureText: true,
            enabled: !busy,
            textInputAction: TextInputAction.done,
            onSubmitted: busy ? null : (_) => _submitManual(),
            decoration: InputDecoration(
              labelText: t.addServer.password,
              prefixIcon: const AppIcon(Symbols.lock_rounded, fill: 1),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            key: const ValueKey('server-sign-in-submit'),
            onPressed: busy ? null : _submitManual,
            icon: busy ? const LoadingIndicatorBox() : const AppIcon(Symbols.login_rounded, fill: 1),
            label: Text(t.addServer.signIn),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickConnectEntry(ThemeData theme) {
    final radius = BorderRadius.circular(maybeTokens(context)?.radiusLg ?? 16);
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: radius,
        border: Border.all(color: theme.colorScheme.onSurface.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: .stretch,
        children: [
          Text(t.auth.quickConnect, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text(
            t.auth.quickConnectEntryHint,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
              height: 1.5,
            ),
          ),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            key: const ValueKey('server-sign-in-quick-connect'),
            onPressed: busy ? null : _startQuickConnect,
            icon: const AppIcon(Symbols.tap_and_play_rounded, fill: 1),
            label: Text(t.auth.useQuickConnect),
          ),
        ],
      ),
    );
  }
}

/// A person the server publishes. The picture is the button: the whole tile
/// is one tap target, because on a phone a 60pt circle is the smallest thing
/// someone should have to hit to start watching.
class _UserTile extends StatelessWidget {
  final PublicServerUser user;
  final String baseUrl;
  final VoidCallback? onTap;

  const _UserTile({required this.user, required this.baseUrl, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return FocusableWrapper(
      disableScale: true,
      delegateFocusBorder: true,
      descendantsAreFocusable: false,
      onSelect: onTap,
      child: CardFocusBorder(
        borderRadii: BorderRadius.circular(maybeTokens(context)?.radiusLg ?? 16),
        strokeAlign: BorderSide.strokeAlignInside,
        child: Material(
          color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(maybeTokens(context)?.radiusLg ?? 16),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(maybeTokens(context)?.radiusLg ?? 16),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 14),
              child: Column(
                mainAxisSize: .min,
                children: [
                  _Avatar(
                    name: user.name,
                    imageUrl: publicUserAvatarUrl(baseUrl: baseUrl, userId: user.id, tag: user.primaryImageTag),
                    size: 64,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    user.name,
                    maxLines: 1,
                    overflow: .ellipsis,
                    textAlign: .center,
                    style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    user.hasPassword ? t.auth.userHasPassword : t.auth.userNoPassword,
                    maxLines: 1,
                    overflow: .ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// "Someone else": the way into a typed username, for accounts the server
/// keeps out of its public list.
class _OtherUserTile extends StatelessWidget {
  final VoidCallback? onTap;

  const _OtherUserTile({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final radius = BorderRadius.circular(maybeTokens(context)?.radiusLg ?? 16);
    return FocusableWrapper(
      disableScale: true,
      delegateFocusBorder: true,
      descendantsAreFocusable: false,
      onSelect: onTap,
      child: CardFocusBorder(
        borderRadii: radius,
        strokeAlign: BorderSide.strokeAlignInside,
        child: Material(
          color: Colors.transparent,
          borderRadius: radius,
          child: InkWell(
            onTap: onTap,
            borderRadius: radius,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 14),
              child: Column(
                mainAxisSize: .min,
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: theme.colorScheme.onSurface.withValues(alpha: 0.22)),
                    ),
                    alignment: .center,
                    child: AppIcon(
                      Symbols.person_add_rounded,
                      fill: 1,
                      size: 26,
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    t.auth.otherUser,
                    maxLines: 1,
                    overflow: .ellipsis,
                    textAlign: .center,
                    style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    t.auth.otherUserHint,
                    maxLines: 1,
                    overflow: .ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Circle with the server's picture, or the person's initial on a stable
/// colour when there is no picture or it fails to load — the same fallback the
/// profile switcher uses, so a person looks the same before and after sign-in.
class _Avatar extends StatelessWidget {
  final String name;
  final String? imageUrl;
  final double size;

  const _Avatar({required this.name, required this.imageUrl, required this.size});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final url = imageUrl;
    final mem = (size * MediaQuery.devicePixelRatioOf(context)).round();
    Widget fallback() => Container(
      color: colorForName(name, theme),
      alignment: .center,
      child: Text(
        initialOf(name),
        style: TextStyle(color: Colors.white, fontSize: size * 0.42, fontWeight: .w600, height: 1.0),
      ),
    );
    return ClipOval(
      child: SizedBox(
        width: size,
        height: size,
        child: url == null
            ? fallback()
            : Image(
                image: MediaImageHelper.serverArtworkProvider(imageUrl: url, memWidth: mem, memHeight: mem),
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => fallback(),
                frameBuilder: (context, child, frame, wasSynchronouslyLoaded) =>
                    wasSynchronouslyLoaded || frame != null ? child : fallback(),
              ),
      ),
    );
  }
}
