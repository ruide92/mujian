import 'dart:ui';
import 'package:flutter/material.dart';

/// Display serif, for titles that name a work: hero names, detail headers,
/// and the captions on full-bleed artwork.
///
/// `Mujian Serif SC` is a Noto Serif SC derivative instanced to wght=600 and
/// subset to GB2312, so rarer glyphs fall through to [displaySerifFallback].
///
/// Never applied in `_readingTextTheme`: `displaySmall` and `headlineMedium`
/// are also what the pairing codes, the connection code and the TV number
/// spinner use, and a proportional serif would misalign their digits. Call
/// sites opt in through [withDisplaySerif] instead.
const String displaySerif = 'Mujian Serif SC';

/// CJK faces the display serif falls back to when a title uses a glyph outside
/// its GB2312 subset. The bundled families are always present; see pubspec.
const List<String> displaySerifFallback = ['Go Noto Current', 'Go Noto Current Hangul'];

/// Applies the display serif to [style], fallback included.
///
/// The fallback is applied here rather than left to `ThemeData` for the same
/// reason documented on `_readingTextTheme`: a style derived with `copyWith`
/// carries its own family list, so a theme-level fallback never reaches it and
/// a rare glyph would render as a missing-glyph box.
TextStyle? withDisplaySerif(TextStyle? style) =>
    style?.copyWith(fontFamily: displaySerif, fontFamilyFallback: displaySerifFallback);

MonoTokens tokens(BuildContext context) => Theme.of(context).extension<MonoTokens>()!;

/// Null-safe [tokens] for surfaces that can render outside the app theme —
/// widget tests with a bare `MaterialApp`, or a dialog hosted by a nested
/// navigator that never received the extension. Prefer [tokens] in app code.
MonoTokens? maybeTokens(BuildContext context) => Theme.of(context).extension<MonoTokens>();

/// Tokens for chrome painted over video.
///
/// Player overlays sit on a black scrim even under a light app theme, so they
/// cannot use [MonoTokens.text] (which would turn the controls black on a
/// bright frame). The fallback keeps widget tests with a bare `MaterialApp`
/// readable and matches the production overlay palette.
MonoTokens playerTokens(BuildContext context) => maybeTokens(context) ?? MonoTokens.playerFallback;

/// M3E connected-group geometry for item [index] of a [count]-item group:
/// large radii on the group's outer corners, small radii between adjacent
/// items. Pair with `MonoTokens.groupGap` spacing for the hairline gaps.
BorderRadius groupItemRadii(BuildContext context, int index, int count) {
  final t = tokens(context);
  return BorderRadius.vertical(
    top: Radius.circular(index == 0 ? t.radiusLg : t.radiusXs),
    bottom: Radius.circular(index == count - 1 ? t.radiusLg : t.radiusXs),
  );
}

@immutable
class MonoTokens extends ThemeExtension<MonoTokens> {
  /// Effectively-stadium radius for pill shapes; the renderer proportionally
  /// clamps oversized RRect radii (same trick as FocusableButton).
  static const double radiusFull = 100;

  /// Player chrome palette used when no themed extension is available.
  static const MonoTokens playerFallback = MonoTokens(
    radiusSm: 8,
    radiusMd: 12,
    radiusLg: 20,
    radiusXs: 5,
    groupGap: 2,
    space: 12,
    fast: Duration(milliseconds: 120),
    normal: Duration(milliseconds: 200),
    slow: Duration(milliseconds: 300),
    expressive: Duration(milliseconds: 350),
    bg: Color(0xFF0E0F12),
    surface: Color(0xFF15171C),
    outline: Color(0x1FFFFFFF),
    text: Color(0xFFEDEDED),
    textMuted: Color(0x99EDEDED),
    accent: Color(0xFFEDEDED),
  );

  final double radiusSm;
  final double radiusMd;

  /// Outer corners of M3E grouped-list cards and connected button groups.
  final double radiusLg;

  /// Inner corners between adjacent items of an M3E group.
  final double radiusXs;

  /// Gap between adjacent items of an M3E group.
  final double groupGap;

  final double space;
  final Duration fast;
  final Duration normal;
  final Duration slow;

  /// M3E shape-morph duration (segment square→pill and friends).
  final Duration expressive;
  final Color bg;
  final Color surface;
  final Color outline;
  final Color text;
  final Color textMuted;

  /// Interactive and selected-state colour; equal to [text] on the built-in
  /// themes. Mirrors `colorScheme.primary`.
  final Color accent;

  /// Chrome painted over the video scrim. These stay light under a light app
  /// theme: the scrim is dark regardless of the surrounding palette.
  final Color playerText;
  final Color playerTextMuted;
  final Color playerTextSubtle;
  final Color playerAccent;
  final Color playerScrim;

  const MonoTokens({
    required this.radiusSm,
    required this.radiusMd,
    required this.radiusLg,
    required this.radiusXs,
    required this.groupGap,
    required this.space,
    required this.fast,
    required this.normal,
    required this.slow,
    required this.expressive,
    required this.bg,
    required this.surface,
    required this.outline,
    required this.text,
    required this.textMuted,
    required this.accent,
    this.playerText = const Color(0xFFFFFFFF),
    this.playerTextMuted = const Color(0xB3FFFFFF),
    this.playerTextSubtle = const Color(0x8AFFFFFF),
    this.playerAccent = const Color(0xFFFFC107),
    this.playerScrim = const Color(0xFF000000),
  });

  @override
  MonoTokens copyWith({
    double? radiusSm,
    double? radiusMd,
    double? radiusLg,
    double? radiusXs,
    double? groupGap,
    double? space,
    Duration? fast,
    Duration? normal,
    Duration? slow,
    Duration? expressive,
    Color? bg,
    Color? surface,
    Color? outline,
    Color? text,
    Color? textMuted,
    Color? accent,
    Color? playerText,
    Color? playerTextMuted,
    Color? playerTextSubtle,
    Color? playerAccent,
    Color? playerScrim,
  }) => MonoTokens(
    radiusSm: radiusSm ?? this.radiusSm,
    radiusMd: radiusMd ?? this.radiusMd,
    radiusLg: radiusLg ?? this.radiusLg,
    radiusXs: radiusXs ?? this.radiusXs,
    groupGap: groupGap ?? this.groupGap,
    space: space ?? this.space,
    fast: fast ?? this.fast,
    normal: normal ?? this.normal,
    slow: slow ?? this.slow,
    expressive: expressive ?? this.expressive,
    bg: bg ?? this.bg,
    surface: surface ?? this.surface,
    outline: outline ?? this.outline,
    text: text ?? this.text,
    textMuted: textMuted ?? this.textMuted,
    accent: accent ?? this.accent,
    playerText: playerText ?? this.playerText,
    playerTextMuted: playerTextMuted ?? this.playerTextMuted,
    playerTextSubtle: playerTextSubtle ?? this.playerTextSubtle,
    playerAccent: playerAccent ?? this.playerAccent,
    playerScrim: playerScrim ?? this.playerScrim,
  );

  @override
  ThemeExtension<MonoTokens> lerp(covariant MonoTokens? other, double t) {
    if (other == null) return this;
    Color lerpC(Color a, Color b) => Color.lerp(a, b, t)!;
    Duration lerpD(Duration a, Duration b) =>
        Duration(milliseconds: lerpDouble(a.inMilliseconds.toDouble(), b.inMilliseconds.toDouble(), t)!.round());
    return MonoTokens(
      radiusSm: lerpDouble(radiusSm, other.radiusSm, t)!,
      radiusMd: lerpDouble(radiusMd, other.radiusMd, t)!,
      radiusLg: lerpDouble(radiusLg, other.radiusLg, t)!,
      radiusXs: lerpDouble(radiusXs, other.radiusXs, t)!,
      groupGap: lerpDouble(groupGap, other.groupGap, t)!,
      space: lerpDouble(space, other.space, t)!,
      fast: lerpD(fast, other.fast),
      normal: lerpD(normal, other.normal),
      slow: lerpD(slow, other.slow),
      expressive: lerpD(expressive, other.expressive),
      bg: lerpC(bg, other.bg),
      surface: lerpC(surface, other.surface),
      outline: lerpC(outline, other.outline),
      text: lerpC(text, other.text),
      textMuted: lerpC(textMuted, other.textMuted),
      accent: lerpC(accent, other.accent),
      playerText: lerpC(playerText, other.playerText),
      playerTextMuted: lerpC(playerTextMuted, other.playerTextMuted),
      playerTextSubtle: lerpC(playerTextSubtle, other.playerTextSubtle),
      playerAccent: lerpC(playerAccent, other.playerAccent),
      playerScrim: lerpC(playerScrim, other.playerScrim),
    );
  }
}
