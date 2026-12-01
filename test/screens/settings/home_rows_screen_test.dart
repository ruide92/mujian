import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/i18n/strings.g.dart';
import 'package:plezy/media/media_hub.dart';
import 'package:plezy/screens/settings/home_rows_screen.dart';
import 'package:plezy/services/settings_service.dart';
import 'package:plezy/theme/mono_theme.dart';

import '../../test_helpers/prefs.dart';

MediaHub _hub(String identifier, String title, {String? serverName = 'NAS'}) => MediaHub(
  id: 'raw-$identifier',
  identifier: identifier,
  title: title,
  type: 'mixed',
  serverId: 'srv-1',
  serverName: serverName,
  items: const [],
);

void main() {
  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    LocaleSettings.setLocaleSync(AppLocale.en);
    await SettingsService.getInstance();
  });

  Future<void> pumpEditor(WidgetTester tester, List<MediaHub> hubs) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: monoTheme(MonoPalette.dark),
        home: HomeRowsScreen(hubs: hubs),
      ),
    );
    await tester.pumpAndSettle();
  }

  List<String> order() => SettingsService.instance.read(SettingsService.homeHubOrder);
  List<String> hidden() => SettingsService.instance.read(SettingsService.homeHubHidden);

  testWidgets('lists the rows a server returned, in server order', (tester) async {
    await pumpEditor(tester, [_hub('a', 'Continue Watching'), _hub('b', 'Recently Added')]);

    expect(find.text('Continue Watching'), findsOneWidget);
    expect(find.text('Recently Added'), findsOneWidget);
  });

  testWidgets('moving a row down writes the arrangement', (tester) async {
    await pumpEditor(tester, [_hub('a', 'Continue Watching'), _hub('b', 'Recently Added')]);

    // The arrows are per row, top to bottom; the first row's "down" is the
    // first down arrow in the list.
    await tester.tap(find.byTooltip(t.settings.homeRowMoveDown).first);
    await tester.pumpAndSettle();

    expect(order(), ['srv-1:b', 'srv-1:a']);
  });

  testWidgets('the first row cannot move up and the last cannot move down', (tester) async {
    await pumpEditor(tester, [_hub('a', 'First'), _hub('b', 'Second')]);

    IconButton buttonFor(String tooltip, {bool first = true}) {
      final finder = find.ancestor(
        of: (first ? find.byTooltip(tooltip).first : find.byTooltip(tooltip).last),
        matching: find.byType(IconButton),
      );
      return tester.widget<IconButton>(finder.first);
    }

    final up = buttonFor(t.settings.homeRowMoveUp);
    final down = buttonFor(t.settings.homeRowMoveDown, first: false);
    expect(up.onPressed, isNull);
    expect(down.onPressed, isNull);
  });

  testWidgets('hiding a row records it without dropping it from the editor', (tester) async {
    await pumpEditor(tester, [_hub('a', 'Continue Watching'), _hub('b', 'Recently Added')]);

    await tester.tap(find.byTooltip(t.settings.homeRowHide).first);
    await tester.pumpAndSettle();

    expect(hidden(), ['srv-1:a']);
    // Still listed, with the "show" affordance: turning it back on has to be
    // possible from the same page.
    expect(find.text('Continue Watching'), findsOneWidget);
    expect(find.byTooltip(t.settings.homeRowShow), findsOneWidget);
  });

  testWidgets('reset clears both lists instead of pinning today"s order', (tester) async {
    await pumpEditor(tester, [_hub('a', 'Continue Watching'), _hub('b', 'Recently Added')]);

    await tester.tap(find.byTooltip(t.settings.homeRowMoveDown).first);
    await tester.tap(find.byTooltip(t.settings.homeRowHide).first);
    await tester.pumpAndSettle();
    expect(order(), isNotEmpty);
    expect(hidden(), isNotEmpty);

    await tester.tap(find.text(t.settings.homeRowsReset));
    await tester.pumpAndSettle();

    expect(order(), isEmpty);
    expect(hidden(), isEmpty);
  });

  testWidgets('an empty home says why the page is empty', (tester) async {
    await pumpEditor(tester, const []);

    expect(find.text(t.settings.homeRowsEmpty), findsOneWidget);
  });
}
