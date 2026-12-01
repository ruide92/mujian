import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/theme/mono_theme.dart';
import 'package:plezy/theme/mono_tokens.dart';

void main() {
  test('light page palette does not darken the video overlay', () {
    final tokens = monoTheme(MonoPalette.light).extension<MonoTokens>()!;

    expect(tokens.text, const Color(0xFF111111));
    expect(tokens.playerText, const Color(0xFFFFFFFF));
    expect(tokens.playerTextMuted, const Color(0xB3FFFFFF));
    expect(tokens.playerTextSubtle, const Color(0x8AFFFFFF));
    expect(tokens.playerScrim, const Color(0xFF000000));
  });

  test('player colours survive copyWith and extension lerp', () {
    const base = MonoTokens.playerFallback;
    final custom = base.copyWith(playerText: const Color(0xFF112233), playerAccent: const Color(0xFFFF0000));
    final lerped = base.lerp(custom, 1.0) as MonoTokens;

    expect(custom.playerText, const Color(0xFF112233));
    expect(lerped.playerText, const Color(0xFF112233));
    expect(lerped.playerAccent, const Color(0xFFFF0000));
    expect(lerped.playerScrim, base.playerScrim);
  });
}
