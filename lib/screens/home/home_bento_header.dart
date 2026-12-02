import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:plezy/widgets/app_icon.dart';

import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/platform_detector.dart';

/// Editorial first screen: one large feature card and two supporting tiles.
///
/// Replaces the inherited full-bleed hero carousel on everything except TV.
/// Two problems it fixes, both visible in the audit:
///   1. the hero and the "Continue Watching" row showed the *same* items twice,
///      and the hero auto-advanced every 8s, so the first thing on screen moved
///      while you were reading it;
///   2. the hero was edge-to-edge, so the only "design" on the home screen was
///      a photograph with text over it — no card, no grouping, no hierarchy.
///
/// A bento block gives the same information a fixed composition: the thing you
/// were watching is the largest object on screen and stays put, the next two
/// are legible at a glance, and the recommendation rows below start at a real
/// boundary instead of bleeding out of a picture.
///
/// TV keeps the cinematic carousel — a ten-foot UI wants one thing at a time,
/// and the D-pad focus model is built around it.
class HomeBentoHeader extends StatelessWidget {
  const HomeBentoHeader({
    super.key,
    required this.items,
    required this.artworkBuilder,
    required this.onPlay,
    required this.onOpenDetail,
    this.onRemove,
    this.maxItems = 3,
  });

  /// Continue-watching items, most recent first.
  final List<MediaItem> items;

  /// Supplied by the screen so Plex/Jellyfin URL construction and the
  /// crossfading backdrop stay in one place.
  final Widget Function(BuildContext context, MediaItem item, Size size) artworkBuilder;

  final void Function(MediaItem item) onPlay;
  final void Function(MediaItem item) onOpenDetail;

  /// Long-press escape hatch, mirroring the "remove from continue watching"
  /// action the horizontal row used to own.
  final void Function(MediaItem item)? onRemove;

  final int maxItems;

  @override
  Widget build(BuildContext context) {
    final visible = items.take(maxItems).toList(growable: false);
    if (visible.isEmpty) return const SizedBox.shrink();

    final width = MediaQuery.sizeOf(context).width;
    final inset = width >= 1200 ? 32.0 : 16.0;
    final topInset = MediaQuery.paddingOf(context).top + kToolbarHeight + 14;
    final isWide = width >= 900;
    final theme = Theme.of(context);

    return Padding(
      padding: EdgeInsets.fromLTRB(inset, topInset, inset, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildEyebrow(theme),
          const SizedBox(height: 10),
          if (isWide)
            SizedBox(
              height: _wideHeight(context, width - inset * 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(flex: 7, child: _buildFeature(context, visible.first)),
                  const SizedBox(width: 16),
                  Expanded(
                    flex: 3,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 1; i < visible.length; i++) ...[
                          if (i > 1) const SizedBox(height: 16),
                          Expanded(child: _buildTile(context, visible[i])),
                        ],
                        if (visible.length == 1) const Expanded(child: SizedBox.shrink()),
                      ],
                    ),
                  ),
                ],
              ),
            )
          else ...[
            AspectRatio(aspectRatio: 16 / 10, child: _buildFeature(context, visible.first)),
            if (visible.length > 1) ...[
              const SizedBox(height: 16),
              SizedBox(
                height: 132,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 1; i < visible.length; i++) ...[
                      if (i > 1) const SizedBox(width: 16),
                      Expanded(child: _buildTile(context, visible[i])),
                    ],
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildEyebrow(ThemeData theme) {
    return Row(
      children: [
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(color: theme.colorScheme.primary, shape: BoxShape.circle),
        ),
        const SizedBox(width: 8),
        Text(
          t.discover.continueWatching,
          style: theme.textTheme.titleSmall?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.72),
            letterSpacing: 0.4,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  /// Height for the wide composition, derived from the feature card's width so
  /// the two columns end on the same line whether the window is 1000px or 1600px.
  double _wideHeight(BuildContext context, double contentWidth) {
    final featureWidth = contentWidth * 0.7 - 12;
    final sideWidth = contentWidth * 0.3 - 12;
    final featureHeight = featureWidth * 9 / 16;
    // Two 16:9 tiles plus the gap must fit the same height, or the right column
    // overflows the feature card.
    final sideHeight = (sideWidth * 9 / 16) * 2 + 12;
    final natural = featureHeight > sideHeight ? featureHeight : sideHeight;
    // On a very wide window the 16:9 feature would grow past the viewport and
    // push every recommendation row below the fold; the first screen should
    // still read as "one screen".
    final cap = MediaQuery.sizeOf(context).height * 0.56;
    return natural > cap ? cap : natural;
  }

  Widget _buildFeature(BuildContext context, MediaItem item) {
    final theme = Theme.of(context);
    final radius = BorderRadius.circular(maybeTokens(context)?.radiusLg ?? 20);
    return _PressableCard(
      radius: radius,
      semanticLabel: item.displayTitle,
      onTap: () => onPlay(item),
      onLongPress: onRemove == null ? null : () => onRemove!(item),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = Size(constraints.maxWidth, constraints.maxHeight);
          return Stack(
            fit: StackFit.expand,
            children: [
              artworkBuilder(context, item, size),
              // Two-stop scrim: keeps the top of the frame clean while giving
              // the text block a stable floor on any artwork.
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: [0.0, 0.45, 1.0],
                    colors: [Color(0x33000000), Color(0x00000000), Color(0xE6000000)],
                  ),
                ),
              ),
              Positioned(
                left: 22,
                right: 22,
                bottom: 20,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (item.grandparentTitle != null)
                      Text(
                        item.grandparentTitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: Colors.white.withValues(alpha: 0.74),
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    const SizedBox(height: 4),
                    Text(
                      item.title ?? '',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: withDisplaySerif(theme.textTheme.headlineSmall)?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        height: 1.15,
                      ),
                    ),
                    const SizedBox(height: 14),
                    _ProgressLine(item: item, light: false),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        _PillButton(
                          icon: Symbols.play_arrow_rounded,
                          label: t.common.resume,
                          onPressed: () => onPlay(item),
                        ),
                        const SizedBox(width: 8),
                        _GhostButton(
                          icon: Symbols.info_rounded,
                          label: t.common.details,
                          onPressed: () => onOpenDetail(item),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildTile(BuildContext context, MediaItem item) {
    final theme = Theme.of(context);
    return _PressableCard(
      // Same corner radius as the promoted feature card. A 20dp radius beside a
      // 12dp one reads as two different component families sitting in the same
      // block, which is what made the header look assembled rather than laid out.
      radius: BorderRadius.circular(maybeTokens(context)?.radiusLg ?? 20),
      semanticLabel: item.displayTitle,
      // Tiles open the item rather than resuming it. The promoted card is the
      // play affordance; a third-of-a-column tile is too small a target to drop
      // someone straight into playback, and the detail page is one click from
      // playing anyway. Long-press stays the "remove from Continue Watching"
      // escape hatch.
      onTap: () => onOpenDetail(item),
      onLongPress: onRemove == null ? null : () => onRemove!(item),
      child: Stack(
        fit: StackFit.expand,
        children: [
          LayoutBuilder(
            builder: (context, constraints) =>
                artworkBuilder(context, item, Size(constraints.maxWidth, constraints.maxHeight)),
          ),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: [0.35, 1.0],
                colors: [Color(0x00000000), Color(0xE6000000)],
              ),
            ),
          ),
          Positioned(
            left: 14,
            right: 14,
            bottom: 12,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  item.grandparentTitle ?? item.title ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(color: Colors.white, fontWeight: FontWeight.w600),
                ),
                if (item.grandparentTitle != null)
                  Text(
                    item.title ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: Colors.white.withValues(alpha: 0.7)),
                  ),
                const SizedBox(height: 8),
                _ProgressLine(item: item, light: true, compact: true),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Progress + "N min left", the one piece of state that makes a continue-
/// watching block worth its space.
class _ProgressLine extends StatelessWidget {
  const _ProgressLine({required this.item, required this.light, this.compact = false});

  final MediaItem item;
  final bool light;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final duration = item.durationMs;
    final offset = item.viewOffsetMs;
    if (duration == null || duration <= 0 || offset == null || offset <= 0) return const SizedBox.shrink();
    final progress = (offset / duration).clamp(0.0, 1.0);
    final remainingMinutes = ((duration - offset) / 60000).round();
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(
            value: progress,
            minHeight: compact ? 2.5 : 3,
            backgroundColor: Colors.white.withValues(alpha: 0.24),
            valueColor: AlwaysStoppedAnimation(theme.colorScheme.primary),
          ),
        ),
        if (remainingMinutes > 0) ...[
          const SizedBox(height: 6),
          Text(
            t.discover.minutesLeft(minutes: remainingMinutes),
            style: theme.textTheme.labelSmall?.copyWith(color: Colors.white.withValues(alpha: compact ? 0.62 : 0.72)),
          ),
        ],
      ],
    );
  }
}

/// Rounded, clipped, hover-aware surface. Deliberately not an `InkWell`: the
/// app installs `NoSplash` and paints its own hover affordances.
class _PressableCard extends StatefulWidget {
  const _PressableCard({
    required this.child,
    required this.radius,
    required this.onTap,
    required this.semanticLabel,
    this.onLongPress,
  });

  final Widget child;
  final BorderRadius radius;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final String semanticLabel;

  @override
  State<_PressableCard> createState() => _PressableCardState();
}

class _PressableCardState extends State<_PressableCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final pointerOnly = !PlatformDetector.isTV();
    return Semantics(
      button: true,
      label: widget.semanticLabel,
      child: MouseRegion(
        cursor: pointerOnly ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          child: AnimatedScale(
            scale: _hovered ? 1.006 : 1.0,
            duration: maybeTokens(context)?.fast ?? const Duration(milliseconds: 120),
            curve: Curves.easeOut,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: widget.radius,
                border: Border.all(color: Colors.white.withValues(alpha: _hovered ? 0.22 : 0.08), width: 1),
              ),
              child: ClipRRect(borderRadius: widget.radius, child: widget.child),
            ),
          ),
        ),
      ),
    );
  }
}

class _PillButton extends StatelessWidget {
  const _PillButton({required this.icon, required this.label, required this.onPressed});

  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        backgroundColor: Colors.white,
        foregroundColor: const Color(0xFF0E0E11),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
      ),
      icon: AppIcon(icon, fill: 1, size: 18, color: const Color(0xFF0E0E11)),
      label: Text(label),
    );
  }
}

class _GhostButton extends StatelessWidget {
  const _GhostButton({required this.icon, required this.label, required this.onPressed});

  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        foregroundColor: Colors.white.withValues(alpha: 0.88),
        textStyle: const TextStyle(fontWeight: FontWeight.w500, fontSize: 14),
      ),
      icon: AppIcon(icon, fill: 1, size: 18, color: Colors.white.withValues(alpha: 0.88)),
      label: Text(label),
    );
  }
}
