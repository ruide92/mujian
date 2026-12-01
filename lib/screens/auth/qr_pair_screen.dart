import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:plezy/widgets/app_icon.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../connection/connection.dart';
import '../../exceptions/media_server_exceptions.dart';
import '../../focus/focusable_button.dart';
import '../../focus/key_event_utils.dart';
import '../../i18n/strings.g.dart';
import '../../profiles/active_profile_binder.dart';
import '../../profiles/active_profile_provider.dart';
import '../../profiles/profile.dart';
import '../../profiles/profile_connection.dart';
import '../../services/jellyfin_auth_header.dart';
import '../../services/jellyfin_auth_service.dart';
import '../../services/jellyfin_endpoint_discovery.dart';
import '../../services/pairing/pairing_server.dart';
import '../../services/storage_service.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/app_logger.dart';
import '../../utils/app_version.dart';
import '../../utils/device_identity.dart';
import '../settings/connection_persistence.dart';

/// Scan-to-sign-in: this device shows a QR, the phone opens it and types the
/// library credentials, we do the MediaBrowser authentication.
///
/// Why the phone is the input surface rather than the receiver: pairing needs a
/// rendezvous, and a real "TV shows code, phone authorises" flow needs a cloud
/// account service in the middle. 幕间 has none — and the whole point of this
/// fork is that nothing depends on someone else's server. Serving the form from
/// our own LAN socket gives the same result (no password typed on the big
/// screen, no second app to install) with zero infrastructure.
///
/// Pops `true` once the connection is durably provisioned.
class QrPairScreen extends StatefulWidget {
  const QrPairScreen({super.key});

  @override
  State<QrPairScreen> createState() => _QrPairScreenState();
}

enum _PairPhase { waiting, authenticating }

class _QrPairScreenState extends State<QrPairScreen> {
  PairingSession? _session;
  StreamSubscription<PairingSubmission>? _submissionSub;
  bool _starting = true;
  String? _fatalError;
  String? _attemptError;
  _PairPhase _phase = _PairPhase.waiting;

  @override
  void initState() {
    super.initState();
    unawaited(_begin());
  }

  @override
  void dispose() {
    unawaited(_submissionSub?.cancel());
    unawaited(_session?.close());
    super.dispose();
  }

  Future<void> _begin() async {
    await _session?.close();
    await _submissionSub?.cancel();
    _session = null;
    _submissionSub = null;
    if (!mounted) return;
    setState(() {
      _starting = true;
      _fatalError = null;
      _attemptError = null;
      _phase = _PairPhase.waiting;
    });

    try {
      final session = await PairingServer.start();
      if (!mounted) {
        await session.close();
        return;
      }
      setState(() {
        _session = session;
        _starting = false;
      });
      _submissionSub = session.submissions.listen((submission) => unawaited(_accept(session, submission)));
    } on PairingException catch (error) {
      if (!mounted) return;
      setState(() {
        _starting = false;
        _fatalError = error.message;
      });
    } on Object catch (error) {
      appLogger.e('Pairing could not start', error: error);
      if (!mounted) return;
      setState(() {
        _starting = false;
        _fatalError = t.auth.pairUnsupported;
      });
    }
  }

  Future<void> _accept(PairingSession session, PairingSubmission submission) async {
    if (!mounted) return;
    setState(() {
      _phase = _PairPhase.authenticating;
      _attemptError = null;
    });
    try {
      final connection = await _authenticate(submission);
      await _provision(connection);
      session.reportOutcome(const PairingOutcome.success());
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on Object catch (error) {
      final message = _describe(error);
      appLogger.w('Paired sign-in failed', error: error);
      session.reportOutcome(PairingOutcome.failure(message));
      if (!mounted) return;
      setState(() {
        _phase = _PairPhase.waiting;
        _attemptError = message;
      });
    }
  }

  Future<JellyfinConnection> _authenticate(PairingSubmission submission) async {
    final input = JellyfinEndpointDiscovery.buildUserInputCandidates([submission.baseUrl], dialect: submission.dialect);
    if (input.probeBaseUrls.isEmpty) {
      throw const _PairingMessage('服务器地址无法解析，请检查后重试。');
    }

    final clientVersion = (await AppVersion.current()).versionOrUnknown;
    final identity = await DeviceIdentityService.resolve();
    final auth = JellyfinConnectionAuthService(
      clientName: jellyfinClientName(identity),
      clientVersion: clientVersion,
      deviceName: jellyfinDeviceName(identity),
      dialect: submission.dialect,
    );
    final endpoint = await auth.raceEndpoints(
      input.probeBaseUrls,
      baseUrlsToPersist: input.explicitBaseUrls,
      baseUrlValidationGroups: input.validationBaseUrlGroups,
    );
    final storage = await StorageService.getInstance();
    final deviceId = await storage.getOrCreateClientIdentifier();
    return auth.authenticateByName(
      baseUrl: endpoint.activeBaseUrl,
      baseUrls: endpoint.baseUrls,
      username: submission.username,
      password: submission.password,
      deviceId: deviceId,
      serverInfo: endpoint.serverInfo,
    );
  }

  /// Same provisioning contract as the manual add-server form: bind to the
  /// active profile, or create the first-run local profile when this is a fresh
  /// install. Deliberately does not offer the profile picker — a pairing screen
  /// has no obvious "next" and the phone page is already waiting on a result.
  Future<void> _provision(JellyfinConnection connection) async {
    final activeProfiles = context.read<ActiveProfileProvider>();
    await activeProfiles.initialize();
    if (!mounted) return;

    var boundProfile = activeProfiles.active;
    Profile? firstRunProfile;
    if (boundProfile == null) {
      if (activeProfiles.profiles.isNotEmpty) {
        throw const _PairingMessage('这台设备上已有用户，请先选择用户后再配对。');
      }
      final now = DateTime.now();
      firstRunProfile = Profile.local(
        id: 'local-${const Uuid().v4()}',
        displayName: connection.userName.isNotEmpty ? connection.userName : connection.serverName,
        sortOrder: now.millisecondsSinceEpoch,
        createdAt: now,
      );
      boundProfile = firstRunProfile;
    }

    await persistAndBindConnection(
      context: context,
      connection: connection,
      bindToProfile: ProfileConnection(
        profileId: boundProfile.id,
        connectionId: connection.id,
        userToken: connection.accessToken,
        userIdentifier: connection.userId,
        tokenAcquiredAt: DateTime.now(),
      ),
      firstRunProfile: firstRunProfile,
    );

    if (!mounted) return;
    if (boundProfile.id == activeProfiles.activeId) {
      await context.read<ActiveProfileBinder>().rebindIfActive(boundProfile.id);
    }
  }

  String _describe(Object error) {
    if (error is _PairingMessage) return error.message;
    if (error is MediaServerPinExpiredException) return t.addServer.pinExpired;
    if (error is MediaServerAuthException) return error.display ?? error.message;
    if (error is MediaServerHttpException) {
      return error.display ?? t.addServer.couldNotReachServer(error: error.message);
    }
    if (error is MediaServerUrlException) return error.display ?? error.message;
    return error.toString();
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) => handleBackKeyNavigation(context, event),
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: _buildBody(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _buildBody() {
    final theme = Theme.of(context);
    if (_starting) {
      return [
        const SizedBox(height: 48),
        const Center(child: CircularProgressIndicator()),
        const SizedBox(height: 20),
        Text(t.auth.pairWaiting, textAlign: TextAlign.center, style: _mutedStyle(theme)),
      ];
    }

    final fatal = _fatalError;
    if (fatal != null) {
      return [
        const SizedBox(height: 32),
        const Center(child: AppIcon(Symbols.wifi_off_rounded, fill: 1, size: 40)),
        const SizedBox(height: 20),
        Text(fatal, textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
        const SizedBox(height: 24),
        _buildActions(theme, showRegenerate: true),
      ];
    }

    final session = _session;
    if (session == null) return const [];

    return [
      Text(
        t.auth.pairTitle,
        textAlign: TextAlign.center,
        style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 10),
      Text(t.auth.pairSubtitle, textAlign: TextAlign.center, style: _mutedStyle(theme)),
      const SizedBox(height: 24),
      _buildQrCard(theme, session),
      const SizedBox(height: 18),
      _buildCodeBlock(theme, session),
      if (_attemptError != null) ...[
        const SizedBox(height: 16),
        Text(
          t.auth.pairFailed(error: _attemptError!),
          textAlign: TextAlign.center,
          style: TextStyle(color: theme.colorScheme.error),
        ),
      ],
      const SizedBox(height: 22),
      _buildActions(theme, showRegenerate: true),
    ];
  }

  Widget _buildQrCard(ThemeData theme, PairingSession session) {
    final width = MediaQuery.sizeOf(context).width;
    final size = width > 900 ? 300.0 : (width - 180).clamp(150.0, 240.0);
    return Center(
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          // Always light: scanners need the quiet zone to read, and the page is
          // rendered as pure black modules on white by qr_flutter.
          color: Colors.white,
          borderRadius: BorderRadius.circular(tokens(context).radiusLg),
        ),
        child: SizedBox.square(
          dimension: size,
          child: QrImageView(
            data: session.pairUrl,
            size: size,
            version: QrVersions.auto,
            backgroundColor: Colors.white,
            // Restyle the light mode of the app around a white card; the QR
            // itself must stay high-contrast regardless of theme.
            eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: Color(0xFF0E0E11)),
            dataModuleStyle: const QrDataModuleStyle(
              dataModuleShape: QrDataModuleShape.square,
              color: Color(0xFF0E0E11),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCodeBlock(ThemeData theme, PairingSession session) {
    final muted = _mutedStyle(theme);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Divider(color: theme.colorScheme.outlineVariant)),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(t.auth.pairCodeLabel, style: muted),
            ),
            Expanded(child: Divider(color: theme.colorScheme.outlineVariant)),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          session.code.split('').join(' '),
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineSmall?.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
            letterSpacing: 2,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Text(t.auth.pairManualHint, textAlign: TextAlign.center, style: muted),
        const SizedBox(height: 4),
        SelectableText(
          'http://${session.lanAddress}',
          textAlign: TextAlign.center,
          style: muted.copyWith(fontFamily: 'monospace'),
        ),
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (_phase == _PairPhase.authenticating) ...[
              const SizedBox.square(dimension: 12, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Text(
                _phase == _PairPhase.authenticating ? t.auth.pairConnecting : t.auth.pairWaiting,
                textAlign: TextAlign.center,
                style: muted,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildActions(ThemeData theme, {required bool showRegenerate}) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (showRegenerate)
          FocusableButton(
            onPressed: _begin,
            child: OutlinedButton(
              onPressed: _begin,
              style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 24)),
              child: Text(t.auth.pairRegenerate),
            ),
          ),
        if (showRegenerate) const SizedBox(width: 12),
        FocusableButton(
          onPressed: () => Navigator.of(context).maybePop(),
          child: TextButton(onPressed: () => Navigator.of(context).maybePop(), child: Text(t.common.cancel)),
        ),
      ],
    );
  }

  TextStyle _mutedStyle(ThemeData theme) => (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
    color: theme.colorScheme.onSurface.withValues(alpha: 0.62),
  );
}

/// A failure that already carries copy meant for the user, so [_describe] can
/// hand it straight to the phone instead of "Bad state: ...".
class _PairingMessage implements Exception {
  const _PairingMessage(this.message);

  final String message;
}
