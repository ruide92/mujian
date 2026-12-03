import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:plezy/widgets/app_icon.dart';
import 'package:material_symbols_icons/symbols.dart';
import '../focus/focus_theme.dart';
import '../focus/focusable_wrapper.dart';
import '../mixins/context_menu_tap_mixin.dart';
import '../models/download_models.dart';
import '../providers/download_provider.dart';
import '../providers/watch_state_store.dart';
import 'package:provider/provider.dart';

import '../services/settings_service.dart';
import 'settings_builder.dart';
import '../media/media_item.dart';
import '../media/media_item_types.dart';
import '../widgets/collapsible_text.dart';
import '../widgets/download_status_icon.dart';
import '../widgets/media_progress_bar.dart';
import '../widgets/watched_indicator.dart';
import '../widgets/optimized_media_image.dart';
import '../utils/platform_detector.dart';
import '../utils/formatters.dart';
import '../utils/media_quality_labels.dart';
import '../widgets/media_context_menu.dart';
import '../widgets/placeholder_container.dart';
import '../theme/mono_tokens.dart';
import '../media/media_server_client.dart';

/// Episode card widget with D-pad long-press support
class EpisodeCard extends StatefulWidget {
  final MediaItem episode;
  final MediaServerClient? client;
  final VoidCallback onTap;
  final Future<void> Function(MediaItem source)? onRefresh;
  final Future<void> Function()? onListRefresh;
  final bool autofocus;
  final bool isOffline;
  final String? localPosterPath;
  final FocusNode? focusNode;
  final VoidCallback? onNavigateUp;

  /// Lay the artwork on top of the text instead of beside it.
  ///
  /// The row form keeps a 144px thumbnail next to the copy, which is compact
  /// but makes a season hard to scan: every still is small and the list runs
  /// down one long column. The grid form gives each episode a full-width 16:9
  /// frame so the picture is readable at a glance, and the caller places
  /// several per row.
  final bool gridMode;

  const EpisodeCard({
    super.key,
    required this.episode,
    this.client,
    required this.onTap,
    this.onRefresh,
    this.onListRefresh,
    this.autofocus = false,
    this.isOffline = false,
    this.localPosterPath,
    this.focusNode,
    this.onNavigateUp,
    this.gridMode = false,
  });

  @override
  State<EpisodeCard> createState() => _EpisodeCardState();
}

class _EpisodeCardState extends State<EpisodeCard> with ContextMenuTapMixin<EpisodeCard> {
  MediaItem _effectiveEpisode(BuildContext context) => context.withFreshWatchState(widget.episode);

  /// Duration, air date, rating and quality chips for an episode.
  ///
  /// [singleLine] clamps the whole line to one ellipsized row. The grid relies
  /// on it: tiles in a row are laid out with `CrossAxisAlignment.start` and no
  /// fixed height, so an episode carrying more metadata than its neighbours
  /// (a size label, say) wrapped onto a second line, grew its own tile, and
  /// broke the row's baselines — the caption block juts out under the still.
  Widget _buildEpisodeMetaRow(
    BuildContext context,
    MediaItem episode,
    List<String> qualityLabels, {
    bool singleLine = false,
  }) {
    final mutedStyle = Theme.of(context).textTheme.bodySmall?.copyWith(color: tokens(context).textMuted, fontSize: 12);
    final chips = <Widget>[];

    if (episode.durationMs != null) {
      chips.add(Text(formatDurationTimestamp(Duration(milliseconds: episode.durationMs!)), style: mutedStyle));
    }

    if (episode.originallyAvailableAt != null) {
      chips.add(Text(formatFullDate(episode.originallyAvailableAt!), style: mutedStyle));
    }

    if (episode.userRating != null && episode.userRating! > 0) {
      chips.add(
        Row(
          mainAxisSize: .min,
          children: [
            const Padding(
              padding: .only(top: 2),
              child: AppIcon(Symbols.star_rounded, size: 12, fill: 1, color: Colors.amber),
            ),
            const SizedBox(width: 2),
            Text(
              (episode.userRating! / 2) == (episode.userRating! / 2).truncateToDouble()
                  ? '${(episode.userRating! / 2).toInt()}'
                  : formatRating(episode.userRating! / 2),
              style: mutedStyle,
            ),
          ],
        ),
      );
    }

    for (final label in qualityLabels) {
      chips.add(Text(label, style: mutedStyle));
    }

    if (chips.isEmpty) return const SizedBox.shrink();

    if (singleLine) {
      final spans = <InlineSpan>[];
      for (var i = 0; i < chips.length; i++) {
        if (i > 0) spans.add(TextSpan(text: '  •  ', style: mutedStyle));
        // Each chip stays its own widget — the rating chip is an icon plus a
        // number — so the paragraph never re-wraps it mid-glyph.
        spans.add(WidgetSpan(alignment: .middle, child: chips[i]));
      }
      return Text.rich(
        TextSpan(children: spans),
        style: mutedStyle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }

    final children = <Widget>[];
    for (final chip in chips) {
      if (children.isNotEmpty) {
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text('•', style: mutedStyle),
          ),
        );
      }
      children.add(chip);
    }
    return Wrap(crossAxisAlignment: .center, runSpacing: 4, children: children);
  }

  @override
  Widget build(BuildContext context) {
    return SettingValueBuilder<bool>(
      pref: SettingsService.hideSpoilers,
      builder: (context, hideSpoilers, _) => _buildContent(context, hideSpoilers: hideSpoilers),
    );
  }

  Widget _buildContent(BuildContext context, {required bool hideSpoilers}) {
    final episode = _effectiveEpisode(context);
    final shouldBlur = hideSpoilers && episode.shouldHideSpoiler;
    final qualityLabels = [...buildMediaQualityLabels(episode), ?buildMediaSizeLabel(episode)];

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      // MergeSemantics: one node per card instead of one per text/progress —
      // the per-frame semantics pass scales with node count (see MediaCard).
      // The card has a single action, so merging is safe.
      child: MergeSemantics(
        child: FocusableWrapper(
          focusNode: widget.focusNode,
          autofocus: widget.autofocus,
          enableLongPress: true,
          onNavigateUp: widget.onNavigateUp,
          onSelect: widget.onTap,
          onLongPress: showContextMenuFromTap,
          disableScale: true,
          child: MediaContextMenu(
            key: contextMenuKey,
            item: episode,
            onRefresh: widget.onRefresh,
            onListRefresh: widget.onListRefresh,
            child: InkWell(
              key: Key(episode.id),
              mouseCursor: SystemMouseCursors.click,
              borderRadius: BorderRadius.circular(FocusTheme.defaultBorderRadius),
              onTap: widget.onTap,
              canRequestFocus: false,
              onTapDown: storeTapPosition,
              onLongPress: showContextMenuFromTap,
              onSecondaryTapDown: storeTapPosition,
              onSecondaryTap: showContextMenuFromTap,
              hoverColor: Theme.of(context).colorScheme.surface.withValues(alpha: 0.05),
              child: Container(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(FocusTheme.defaultBorderRadius),
                ),
                // Grid tiles give their artwork the full card width, so the
                // vertical padding that insets the row form would leave a bare
                // strip above the still.
                padding: widget.gridMode ? EdgeInsets.zero : const EdgeInsets.symmetric(vertical: 4),
                child: widget.gridMode
                    ? _buildGridBody(context, episode, shouldBlur: shouldBlur, qualityLabels: qualityLabels)
                    : _buildRowBody(context, episode, shouldBlur: shouldBlur, qualityLabels: qualityLabels),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// VidHub-style layout: a 16:9 still across the card with the title and meta
  /// line underneath. Meant to be placed several per row.
  ///
  /// No synopsis here. It was the single largest thing on the tile — two lines
  /// of body copy under every still — and it is what turned a five-across
  /// season grid back into a two-episode screen. A viewer picking an episode
  /// scans pictures and titles; the summary is one click away on the episode
  /// itself, and the row layout (one tile, full width) still shows it.
  Widget _buildGridBody(
    BuildContext context,
    MediaItem episode, {
    required bool shouldBlur,
    required List<String> qualityLabels,
  }) {
    final titleText = episode.index != null ? '${episode.index}. ${episode.title ?? ''}' : (episode.title ?? '');

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // The still bleeds to the card's edges; only the copy is inset, so the
        // tile reads as artwork with a caption rather than a framed thumbnail.
        ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(
              fit: StackFit.expand,
              children: [
                shouldBlur
                    ? ClipRect(
                        child: ImageFiltered(
                          imageFilter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                          child: _buildEpisodeThumbnail(episode),
                        ),
                      )
                    : _buildEpisodeThumbnail(episode),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.black.withValues(alpha: 0.25)],
                    ),
                  ),
                ),
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.6), shape: BoxShape.circle),
                    child: const AppIcon(Symbols.play_arrow_rounded, fill: 1, color: Colors.white, size: 18),
                  ),
                ),
                Positioned.fill(
                  child: WatchedIndicator(item: episode, size: WatchedIndicatorSize.compact),
                ),
                if ((episode.viewOffsetMs ?? 0) > 0 && (episode.durationMs ?? 0) > 0)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: MediaProgressBar(
                      viewOffset: episode.viewOffsetMs!,
                      duration: episode.durationMs!,
                      minHeight: 3,
                    ),
                  ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(9, 6, 9, 7),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                titleText,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: .bold),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 2),
              _buildEpisodeMetaRow(context, episode, qualityLabels, singleLine: true),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildRowBody(
    BuildContext context,
    MediaItem episode, {
    required bool shouldBlur,
    required List<String> qualityLabels,
  }) {
    return Row(
      crossAxisAlignment: .start,
      children: [
        SizedBox(
          width: 144,
          child: Stack(
            children: [
              ClipRRect(
                borderRadius: const BorderRadius.all(Radius.circular(6)),
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: shouldBlur
                      ? ClipRect(
                          child: ImageFiltered(
                            imageFilter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                            child: _buildEpisodeThumbnail(episode),
                          ),
                        )
                      : _buildEpisodeThumbnail(episode),
                ),
              ),

              Positioned.fill(
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: const BorderRadius.all(Radius.circular(6)),
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.black.withValues(alpha: 0.2)],
                    ),
                  ),
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.6), shape: BoxShape.circle),
                      child: const AppIcon(Symbols.play_arrow_rounded, fill: 1, color: Colors.white, size: 20),
                    ),
                  ),
                ),
              ),

              Positioned.fill(
                child: WatchedIndicator(item: episode, size: WatchedIndicatorSize.compact),
              ),
            ],
          ),
        ),

        const SizedBox(width: 10),

        Expanded(
          child: Column(
            crossAxisAlignment: .start,
            children: [
              Selector<DownloadProvider, _DownloadSlice>(
                selector: (_, p) =>
                    _DownloadSlice.from(p.getProgress(episode.globalKey), p.isQueueing(episode.globalKey)),
                builder: (context, slice, _) {
                  Widget? downloadStatusIcon;

                  // Only show download status in online mode
                  if (!widget.isOffline && episode.serverId != null) {
                    final status = slice.status;
                    final mutedBase = tokens(context).textMuted;

                    if (slice.isQueueing) {
                      downloadStatusIcon = DownloadQueueingSpinner(size: 12, color: mutedBase);
                    } else if (status != null) {
                      final iconSize = status == DownloadStatus.downloading ? 14.0 : 12.0;
                      downloadStatusIcon = DownloadStatusIcon(
                        status: status,
                        size: iconSize,
                        variant: DownloadStatusIconVariant.muted,
                        mutedBase: mutedBase,
                        progress: slice.progressPercent,
                      );
                    }
                    // Note: No icon shown if not downloaded (null)
                  }

                  final index = episode.index;
                  // The prefix mirrors the server-provided episode
                  // number verbatim, including a genuine episode 0.
                  final titleText = index != null ? '$index. ${episode.title!}' : episode.title!;
                  return Row(
                    children: [
                      if (downloadStatusIcon != null) ...[downloadStatusIcon, const SizedBox(width: 8)],
                      Expanded(
                        child: Text(
                          titleText,
                          style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: .bold),
                          maxLines: 2,
                          overflow: .ellipsis,
                        ),
                      ),
                    ],
                  );
                },
              ),

              if (!shouldBlur && episode.summary != null && episode.summary!.isNotEmpty) ...[
                const SizedBox(height: 4),
                if (PlatformDetector.isTV())
                  Text(
                    episode.summary!,
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: tokens(context).textMuted, height: 1.3),
                    maxLines: 3,
                    overflow: .ellipsis,
                  )
                else
                  CollapsibleText(
                    text: episode.summary!,
                    maxLines: 3,
                    small: true,
                    suppressExpandSemantics: true,
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: tokens(context).textMuted, height: 1.3),
                  ),
              ],

              const SizedBox(height: 6),
              _buildEpisodeMetaRow(context, episode, qualityLabels),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEpisodeThumbnail(MediaItem episode) {
    if (widget.isOffline && widget.localPosterPath != null) {
      return OptimizedMediaImage.thumb(
        client: null,
        imagePath: null,
        localFilePath: widget.localPosterPath,
        fit: BoxFit.cover,
        errorWidget: (context, url, error) =>
            const PlaceholderContainer(child: AppIcon(Symbols.movie_rounded, fill: 1, size: 32)),
      );
    }
    if (episode.thumbPath != null) {
      return OptimizedMediaImage.thumb(
        client: widget.client,
        imagePath: episode.thumbPath,
        fit: BoxFit.cover,
        placeholder: (context, url) => const PlaceholderContainer(),
        errorWidget: (context, url, error) =>
            const PlaceholderContainer(child: AppIcon(Symbols.movie_rounded, fill: 1, size: 32)),
      );
    }
    return const PlaceholderContainer(child: AppIcon(Symbols.movie_rounded, fill: 1, size: 32));
  }
}

/// Captures only primitives so Selector equality avoids rebuilds on unrelated
/// download ticks (e.g. other episodes, unused `DownloadProgress` fields).
class _DownloadSlice {
  final DownloadStatus? status;
  final double? progressPercent;
  final bool isQueueing;

  const _DownloadSlice({required this.status, required this.progressPercent, required this.isQueueing});

  factory _DownloadSlice.from(DownloadProgress? p, bool isQueueing) =>
      _DownloadSlice(status: p?.status, progressPercent: p?.progressPercent, isQueueing: isQueueing);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is _DownloadSlice &&
        other.status == status &&
        other.progressPercent == progressPercent &&
        other.isQueueing == isQueueing;
  }

  @override
  int get hashCode => Object.hash(status, progressPercent, isQueueing);
}
