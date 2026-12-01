import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../i18n/strings.g.dart';
import '../models/seerr/seerr_request.dart';
import '../providers/seerr_account_provider.dart';
import '../theme/mono_tokens.dart';
import '../widgets/app_icon.dart';
import '../widgets/focused_scroll_scaffold.dart';

/// Requests this Seerr account made, and where each one stands.
///
/// Discovery answers "what can I ask for"; this answers "what did I ask for,
/// and is it here yet". Without it the only feedback a request ever gets is a
/// toast at submit time, which is gone long before the download finishes.
class SeerrRequestsScreen extends StatefulWidget {
  const SeerrRequestsScreen({super.key});

  @override
  State<SeerrRequestsScreen> createState() => _SeerrRequestsScreenState();
}

class _SeerrRequestsScreenState extends State<SeerrRequestsScreen> {
  List<SeerrRequest> _requests = const [];
  bool _isLoading = true;
  bool _failed = false;
  bool _hasMore = false;
  int _page = 1;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load({bool nextPage = false}) async {
    final generation = ++_generation;
    final client = context.read<SeerrAccountProvider>().catalogClient;
    if (client == null) {
      if (mounted) setState(() => _failed = true);
      return;
    }
    final pageNumber = nextPage ? _page + 1 : 1;
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _failed = false;
    });
    try {
      final page = await client.getRequests(page: pageNumber);
      if (!mounted || generation != _generation) return;
      setState(() {
        _requests = nextPage ? [..._requests, ...page.items] : page.items;
        _hasMore = page.hasMore;
        _page = pageNumber;
        _isLoading = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      // Keep the rows already on screen: a failed refresh is not a reason to
      // wipe the list and replace it with a spinner.
      setState(() {
        _failed = true;
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return FocusedScrollScaffold(
      title: Text(t.seerr.requests),
      actions: [
        IconButton(
          icon: const AppIcon(Symbols.refresh_rounded),
          tooltip: t.common.refresh,
          onPressed: () => unawaited(_load()),
        ),
      ],
      focusableAppBarActions: true,
      slivers: [
        if (_isLoading && _requests.isEmpty)
          const SliverFillRemaining(hasScrollBody: false, child: Center(child: CircularProgressIndicator()))
        else if (_requests.isEmpty && _failed)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppIcon(Symbols.cloud_off_rounded, size: 40, color: colorScheme.onSurfaceVariant),
                    const SizedBox(height: 12),
                    Text(t.seerr.requestsListLoadFailed, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton(onPressed: () => unawaited(_load()), child: Text(t.common.retry)),
                  ],
                ),
              ),
            ),
          )
        else if (_requests.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppIcon(Symbols.inbox_rounded, size: 44, color: colorScheme.onSurface.withValues(alpha: 0.35)),
                    const SizedBox(height: 16),
                    Text(
                      t.seerr.requestsEmpty,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      t.seerr.requestsEmptyHint,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            sliver: SliverList.separated(
              itemCount: _requests.length + (_hasMore ? 1 : 0),
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, index) {
                if (index == _requests.length) {
                  return OutlinedButton.icon(
                    onPressed: _isLoading ? null : () => unawaited(_load(nextPage: true)),
                    icon: const AppIcon(Symbols.expand_more_rounded, size: 18),
                    label: Text(t.seerr.requestsLoadMore),
                  );
                }
                return _RequestTile(request: _requests[index]);
              },
            ),
          ),
        if (_failed && _requests.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(t.seerr.requestsListLoadFailed, style: TextStyle(fontSize: 12, color: colorScheme.error)),
            ),
          ),
      ],
    );
  }
}

class _RequestTile extends StatelessWidget {
  const _RequestTile({required this.request});

  final SeerrRequest request;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final tokens = maybeTokens(context);
    final title = request.media?.title ?? request.media?.name ?? t.common.unknown;
    final seasonNumbers = request.seasons?.map((s) => s.seasonNumber).toList() ?? const <int>[];
    final meta = [
      switch (request.media?.mediaType) {
        'movie' => t.libraries.groupings.movies,
        'tv' => t.libraries.groupings.shows,
        _ => '',
      },
      if (seasonNumbers.isNotEmpty) t.seerr.requestsSeasons(seasons: seasonNumbers.join('、')),
      if (request.requestedBy?.label.isNotEmpty == true) request.requestedBy!.label,
      if (request.createdAt != null) _dateLabel(request.createdAt!),
    ].where((part) => part.isNotEmpty).join(' · ');

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colorScheme.onSurface.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(tokens?.radiusMd ?? 12),
        border: Border.all(color: colorScheme.onSurface.withValues(alpha: 0.06)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 42,
            height: 62,
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(6),
            ),
            child: AppIcon(
              request.media?.mediaType == 'tv' ? Symbols.tv_rounded : Symbols.movie_rounded,
              size: 22,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(meta, maxLines: 2, style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant)),
                ],
                const SizedBox(height: 8),
                _StatusBadge(status: request.status),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _dateLabel(DateTime value) =>
      '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.status});

  final SeerrRequestStatus status;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final label = switch (status) {
      SeerrRequestStatus.pending => t.seerr.requestStatusPending,
      SeerrRequestStatus.approved => t.seerr.requestStatusApproved,
      SeerrRequestStatus.declined => t.seerr.requestStatusDeclined,
      SeerrRequestStatus.failed => t.seerr.requestStatusFailed,
      SeerrRequestStatus.completed => t.seerr.requestStatusCompleted,
    };
    final tone = switch (status) {
      SeerrRequestStatus.completed => const Color(0xFF2E7D32),
      SeerrRequestStatus.declined || SeerrRequestStatus.failed => colorScheme.error,
      SeerrRequestStatus.approved => colorScheme.primary,
      SeerrRequestStatus.pending => const Color(0xFFCC7B19),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: tone.withValues(alpha: 0.5)),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: tone),
      ),
    );
  }
}
