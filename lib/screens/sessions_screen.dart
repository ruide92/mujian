import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../i18n/strings.g.dart';
import '../media/active_session.dart';
import '../media/ids.dart';
import '../media/media_backend.dart';
import '../media/media_item.dart';
import '../media/media_kind.dart';
import '../providers/multi_server_provider.dart';
import '../theme/mono_tokens.dart';
import '../utils/dialogs.dart';
import '../utils/media_image_helper.dart';
import '../utils/provider_extensions.dart';
import '../widgets/app_icon.dart';
import '../widgets/focused_scroll_scaffold.dart';
import 'media_detail_screen.dart';

/// Build the item stub a session row opens, or null when the row cannot name
/// what it is playing.
///
/// Kept out of the screen so the mapping — which is the part that can be wrong
/// — is testable without standing up the whole detail route. The detail screen
/// re-fetches from here, so identity is all that has to be right.
MediaItem? sessionDetailStub(ActiveSession session, MediaBackend backend) {
  final itemId = session.itemId;
  if (itemId == null || session.kind == MediaKind.unknown) return null;
  return MediaItem(
    id: itemId,
    backend: backend,
    kind: session.kind,
    title: session.title,
    thumbPath: session.artworkPath,
    serverId: session.serverId,
    serverName: session.serverName,
  );
}

/// What every server is streaming right now, across all accounts.
///
/// This answers "is someone using the NAS, and on what", which is the question
/// a household actually asks — and when the answer is "someone left a stream
/// running on the bedroom TV", it lets you stop that stream or open the item to
/// see what it is.
///
/// Stopping is destructive for whoever is watching, so it goes through a
/// confirmation and then *optimistically* removes the row: the poll that
/// follows is the only thing allowed to say whether the stream actually ended.
///
/// The list is polled while the page is open — a snapshot that silently ages is
/// worse than no snapshot, since "正在播放" past tense is indistinguishable from
/// live. Polling stops with the route.
class SessionsScreen extends StatefulWidget {
  const SessionsScreen({super.key, this.refreshInterval = const Duration(seconds: 10)});

  @visibleForTesting
  final Duration refreshInterval;

  @override
  State<SessionsScreen> createState() => _SessionsScreenState();
}

class _SessionsScreenState extends State<SessionsScreen> {
  List<ActiveSession> _sessions = const [];
  List<String> _failedServers = const [];
  bool _isLoading = true;
  Timer? _pollTimer;
  int _generation = 0;

  /// Sessions we asked the server to stop.
  ///
  /// Servers take a beat to drop a stream they have been told to kill, so the
  /// row would otherwise flash back for a poll or two. An id stays in here
  /// until the server stops reporting it — at which point there is nothing left
  /// to hide — and leaves immediately if the stop request itself failed.
  final Set<String> _stoppedIds = {};

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    _pollTimer = Timer.periodic(widget.refreshInterval, (_) => unawaited(_load(silent: true)));
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    ++_generation;
    super.dispose();
  }

  /// [silent] keeps the previous rows on screen while a background poll runs, so
  /// the list does not blink every ten seconds.
  Future<void> _load({bool silent = false}) async {
    final generation = ++_generation;
    if (!silent && mounted) setState(() => _isLoading = true);

    final provider = Provider.of<MultiServerProvider>(context, listen: false);
    final serverIds = provider.onlineServerIds;

    final sessions = <ActiveSession>[];
    final failed = <String>[];

    await Future.wait([
      for (final id in serverIds)
        Future<void>(() async {
          final client = provider.getClientForServer(ServerId(id));
          if (client == null) return;
          try {
            final rows = await client.fetchActiveSessions();
            sessions.addAll(rows);
          } catch (_) {
            // One unreachable server must not blank the whole page; the row is
            // reported inline so a partially-down house still renders.
            failed.add(client.serverName ?? id);
          }
        }),
    ]);

    if (!mounted || generation != _generation) return;
    // Forget stops the server has acted on: once it no longer reports the
    // session there is nothing left to keep hidden.
    final reported = sessions.map((s) => s.id).toSet();
    _stoppedIds.removeWhere((id) => !reported.contains(id));
    setState(() {
      _sessions = sessions.where((s) => !_stoppedIds.contains(s.id)).toList();
      _failedServers = failed;
      _isLoading = false;
    });
  }

  /// Open the item a session is playing.
  ///
  /// The detail screen fetches everything below the fold itself, so a stub item
  /// carrying only the identity is enough — but it must know the kind, or it
  /// lays out as an empty container.
  Future<void> _openItem(ActiveSession session) async {
    final provider = Provider.of<MultiServerProvider>(context, listen: false);
    final client = provider.getClientForServer(ServerId(session.serverId));
    if (client == null) return;
    final metadata = sessionDetailStub(session, client.backend);
    if (metadata == null) return;

    await Navigator.of(context).push(mediaDetailRoute(metadata: metadata));
    // Coming back from the detail page is a natural moment to re-ask: the item
    // may have been marked watched, which changes what is playing here.
    if (mounted) unawaited(_load(silent: true));
  }

  /// Ask the server to cut one stream, after saying whose it is.
  Future<void> _stopSession(ActiveSession session) async {
    final who = [session.userName, session.deviceName].whereType<String>().join(' · ');
    final confirmed = await showDeleteConfirmation(
      context,
      title: t.sessions.stopTitle,
      message: who.isEmpty ? t.sessions.stopBodyAnonymous : t.sessions.stopBody(who: who),
      confirmText: t.sessions.stop,
    );
    if (!confirmed || !mounted) return;

    final provider = Provider.of<MultiServerProvider>(context, listen: false);
    final client = provider.getClientForServer(ServerId(session.serverId));
    if (client == null) return;

    setState(() => _stoppedIds.add(session.id));
    var accepted = false;
    try {
      accepted = await client.terminateSession(session.id);
    } catch (_) {
      accepted = false;
    }
    if (!mounted) return;
    if (!accepted) {
      // The stream is untouched — put the row back rather than letting a failed
      // request look like a successful one.
      setState(() => _stoppedIds.remove(session.id));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t.sessions.stopFailed)));
    }
    unawaited(_load(silent: true));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = maybeTokens(context);
    final colorScheme = Theme.of(context).colorScheme;

    return FocusedScrollScaffold(
      title: Text(t.sessions.title),
      actions: [
        IconButton(
          icon: const AppIcon(Symbols.refresh_rounded),
          tooltip: t.common.refresh,
          onPressed: () => unawaited(_load()),
        ),
      ],
      focusableAppBarActions: true,
      slivers: [
        if (_isLoading && _sessions.isEmpty)
          const SliverFillRemaining(hasScrollBody: false, child: Center(child: CircularProgressIndicator()))
        else if (_sessions.isEmpty)
          SliverFillRemaining(hasScrollBody: false, child: _buildEmptyState(colorScheme, tokens))
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            sliver: SliverList.separated(
              itemCount: _sessions.length + (_failedServers.isEmpty ? 0 : 1),
              separatorBuilder: (_, _) => SizedBox(height: tokens?.space ?? 8),
              itemBuilder: (context, index) {
                if (index == _sessions.length) return _buildFailedRow(colorScheme);
                final session = _sessions[index];
                return _SessionTile(
                  session: session,
                  // Only offer the jump when we actually know what we would be
                  // opening; an unknown kind would land on an empty page.
                  onOpen: session.itemId != null && session.kind != MediaKind.unknown
                      ? () => unawaited(_openItem(session))
                      : null,
                  onStop: () => unawaited(_stopSession(session)),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _buildFailedRow(ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          AppIcon(Symbols.cloud_off_rounded, size: 18, color: colorScheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${t.sessions.loadFailed}：${_failedServers.join('、')}',
              style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(ColorScheme colorScheme, MonoTokens? tokens) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppIcon(Symbols.sensors_off_rounded, size: 44, color: colorScheme.onSurface.withValues(alpha: 0.35)),
            const SizedBox(height: 16),
            Text(
              t.sessions.empty,
              textAlign: TextAlign.center,
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600, color: colorScheme.onSurface),
            ),
            const SizedBox(height: 8),
            Text(
              t.sessions.emptyHint,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant, height: 1.5),
            ),
          ],
        ),
      ),
    );
  }
}

class _SessionTile extends StatelessWidget {
  const _SessionTile({required this.session, this.onOpen, this.onStop});

  final ActiveSession session;

  /// Null when the row cannot name the item well enough to open it.
  final VoidCallback? onOpen;

  final VoidCallback? onStop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final tokens = maybeTokens(context);
    final radius = BorderRadius.circular(tokens?.radiusMd ?? 12);

    return Material(
      color: colorScheme.onSurface.withValues(alpha: 0.06),
      borderRadius: radius,
      child: InkWell(
        borderRadius: radius,
        onTap: onOpen,
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(color: colorScheme.onSurface.withValues(alpha: 0.06)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SessionArtwork(session: session),
              const SizedBox(width: 12),
              Expanded(child: _buildBody(theme, colorScheme)),
              if (onStop != null)
                IconButton(
                  icon: const AppIcon(Symbols.stop_circle_rounded, size: 20),
                  color: colorScheme.onSurfaceVariant,
                  tooltip: t.sessions.stop,
                  visualDensity: VisualDensity.compact,
                  onPressed: onStop,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody(ThemeData theme, ColorScheme colorScheme) {
    final muted = TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant);
    final meta = [
      session.userName,
      session.deviceName,
      session.clientName,
    ].whereType<String>().where((part) => part.isNotEmpty).join(' · ');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          session.title ?? t.common.unknown,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
        ),
        if (session.subtitle != null) ...[
          const SizedBox(height: 2),
          Text(session.subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: muted),
        ],
        if (meta.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis, style: muted),
        ],
        const SizedBox(height: 8),
        Row(
          children: [
            if (session.isPaused) _SessionBadge(label: t.sessions.paused, tone: colorScheme.error),
            if (session.isPaused) const SizedBox(width: 6),
            if (session.playMethod != SessionPlayMethod.unknown)
              _SessionBadge(
                label: session.playMethod == SessionPlayMethod.transcode ? t.sessions.transcoding : t.sessions.direct,
                tone: session.playMethod == SessionPlayMethod.transcode
                    ? const Color(0xFFCC7B19)
                    : colorScheme.onSurfaceVariant,
              ),
            if (session.playMethod != SessionPlayMethod.unknown && session.videoLabel != null) const SizedBox(width: 6),
            if (session.videoLabel != null)
              Text(session.videoLabel!, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
            if (session.isLocal) ...[
              const SizedBox(width: 6),
              _SessionBadge(label: t.sessions.localNetwork, tone: colorScheme.onSurfaceVariant),
            ],
            const Spacer(),
            if (session.remaining != null)
              Text(
                t.discover.minutesLeft(minutes: session.remaining!.inMinutes),
                style: TextStyle(fontSize: 11, color: colorScheme.onSurfaceVariant),
              ),
          ],
        ),
        if (session.progress != null) ...[
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(
              value: session.progress,
              minHeight: 3,
              backgroundColor: colorScheme.onSurface.withValues(alpha: 0.12),
            ),
          ),
        ],
      ],
    );
  }
}

class _SessionBadge extends StatelessWidget {
  const _SessionBadge({required this.label, required this.tone});

  final String label;
  final Color tone;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: tone.withValues(alpha: 0.5)),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 10, height: 1.2, fontWeight: FontWeight.w600, color: tone),
      ),
    );
  }
}

class _SessionArtwork extends StatelessWidget {
  const _SessionArtwork({required this.session});

  final ActiveSession session;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(8);
    const width = 104.0;
    const height = 60.0;

    final client = context.tryGetMediaClientForServer(session.serverId);
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    final url = MediaImageHelper.getOptimizedImageUrl(
      client: client,
      thumbPath: session.artworkPath,
      maxWidth: width,
      maxHeight: height,
      pixelRatio: pixelRatio,
      imageType: ImageType.poster,
    );

    final placeholder = ColoredBox(color: colorScheme.surfaceContainerHighest);

    return ClipRRect(
      borderRadius: radius,
      child: SizedBox(
        width: width,
        height: height,
        child: url.isEmpty
            ? placeholder
            : Image(
                image: MediaImageHelper.serverArtworkProvider(
                  imageUrl: url,
                  memWidth: (width * pixelRatio).round(),
                  memHeight: (height * pixelRatio).round(),
                ),
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => placeholder,
              ),
      ),
    );
  }
}
