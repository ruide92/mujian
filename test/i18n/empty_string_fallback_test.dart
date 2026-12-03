import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/i18n/strings.g.dart';

void main() {
  test('completed locale entries override the English fallback', () async {
    final english = await AppLocale.en.build();
    final englishValues = <String>[
      english.videoControls.showPlaybackControls,
      english.videoControls.hidePlaybackControls,
      english.settings.tvCornerSpotlightBackdrop,
      english.settings.tvCornerSpotlightBackdropDescription,
    ];

    expect(englishValues, everyElement(isNotEmpty));

    for (final locale in AppLocale.values.where((locale) => locale != AppLocale.en)) {
      final translations = await locale.build();
      final localizedValues = <String>[
        translations.videoControls.showPlaybackControls,
        translations.videoControls.hidePlaybackControls,
        translations.settings.tvCornerSpotlightBackdrop,
        translations.settings.tvCornerSpotlightBackdropDescription,
      ];

      for (var index = 0; index < localizedValues.length; index++) {
        expect(
          localizedValues[index],
          isNot(englishValues[index]),
          reason: '${locale.name} must provide its own completed translation at index $index',
        );
      }
    }
  });

  test('zh leaves no string to the English fallback', () {
    // `fallback_strategy: base_locale_empty_string` makes an empty entry mean
    // "untranslated", so the Chinese UI silently shows English instead — the
    // playback failure dialog shipped with its "Try transcoding" button in
    // English for exactly this reason. The translation workflow is partial by
    // design for the other locales, but zh is the one this app speaks.
    Map<String, dynamic> load(String name) {
      final file = File('lib/i18n/$name.i18n.json');
      return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    }

    final english = load('en');
    final chinese = load('zh');
    final gaps = <String>[];

    void walk(String prefix, Object? zh, Object? en) {
      if (zh is Map && en is Map) {
        for (final key in zh.keys) {
          walk(prefix.isEmpty ? '$key' : '$prefix.$key', zh[key], en[key]);
        }
        return;
      }
      if (zh is String && zh.isEmpty && en is String && en.isNotEmpty) {
        gaps.add(prefix);
      }
    }

    walk('', chinese, english);
    expect(gaps, isEmpty, reason: 'untranslated zh keys that fall back to English: ${gaps.join(', ')}');
  });
}
