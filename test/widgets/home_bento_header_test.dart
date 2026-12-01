import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/i18n/strings.g.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/screens/home/home_bento_header.dart';
import 'package:plezy/theme/mono_theme.dart';

import '../test_helpers/media_items.dart';

/// The home's first screen from 720 logical pixels up. These tests pin the two
/// things the layout is responsible for — which item is promoted to the feature
/// slot, and that each card routes its own gesture — because the screen-level
/// suite can only assert its *absence* on phone widths.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => LocaleSettings.setLocaleSync(AppLocale.en));

  List<MediaItem> continueWatching(int count) => [
    for (var i = 0; i < count; i++)
      testMediaItem(
        id: 'movie_$i',
        kind: MediaKind.movie,
        title: 'Movie $i',
        durationMs: 7200000,
        viewOffsetMs: 1800000,
      ),
  ];

  Future<void> pumpBento(
    WidgetTester tester,
    List<MediaItem> items, {
    double width = 1280,
    void Function(MediaItem item)? onPlay,
    void Function(MediaItem item)? onOpenDetail,
    void Function(MediaItem item)? onRemove,
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = Size(width, 900);
    addTearDown(() {
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: monoTheme(MonoPalette.dark),
        home: Scaffold(
          body: HomeBentoHeader(
            items: items,
            artworkBuilder: (_, item, size) => ColoredBox(key: ValueKey('art-${item.id}'), color: Colors.black),
            onPlay: onPlay ?? (_) {},
            onOpenDetail: onOpenDetail ?? (_) {},
            onRemove: onRemove,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('promotes the first item and renders the rest as tiles', (tester) async {
    await pumpBento(tester, continueWatching(3));

    // All three slots are painted, the feature card being the first.
    expect(find.text('Movie 0'), findsOneWidget);
    expect(find.text('Movie 1'), findsOneWidget);
    expect(find.text('Movie 2'), findsOneWidget);
    expect(find.text(t.discover.continueWatching), findsOneWidget);

    // The promoted card has its own artwork instance, so it is distinguishable
    // from the tiles that reuse the same builder.
    expect(find.byKey(const ValueKey('art-movie_0')), findsOneWidget);
  });

  testWidgets('caps the row at maxItems so a long list cannot push the rows below the fold', (tester) async {
    await pumpBento(tester, continueWatching(6));

    expect(find.text('Movie 2'), findsOneWidget);
    expect(find.text('Movie 3'), findsNothing);
    expect(find.text('Movie 5'), findsNothing);
  });

  testWidgets('routes the feature card to playback and the tiles to the detail page', (tester) async {
    final played = <String>[];
    final opened = <String>[];
    await pumpBento(
      tester,
      continueWatching(3),
      onPlay: (item) => played.add(item.id),
      onOpenDetail: (item) => opened.add(item.id),
    );

    await tester.tap(find.text('Movie 0'));
    await tester.pump();
    expect(played, ['movie_0'], reason: 'the promoted card is the play affordance');
    expect(opened, isEmpty);

    await tester.tap(find.text('Movie 1'));
    await tester.pump();
    expect(opened, ['movie_1'], reason: 'a tile opens the item instead of resuming it');
    expect(played, ['movie_0']);
  });

  testWidgets('keeps the long-press escape hatch for removing an item', (tester) async {
    final removed = <String>[];
    await pumpBento(tester, continueWatching(2), onRemove: (item) => removed.add(item.id));

    await tester.longPress(find.text('Movie 0'));
    await tester.pump();

    expect(removed, ['movie_0']);
  });

  testWidgets('an empty row renders nothing at all', (tester) async {
    await pumpBento(tester, const []);

    expect(find.byType(HomeBentoHeader), findsOneWidget);
    expect(find.text(t.discover.continueWatching), findsNothing);
    expect(tester.getSize(find.byType(HomeBentoHeader)), Size.zero);
  });

  testWidgets('stacks the tiles under the feature card on a narrow window', (tester) async {
    // 720 is the threshold the screen uses to choose Bento over the carousel;
    // below 900 the two-column composition cannot fit, so the tiles wrap.
    await pumpBento(tester, continueWatching(3), width: 760);

    expect(find.text('Movie 0'), findsOneWidget);
    expect(find.text('Movie 1'), findsOneWidget);
    expect(find.text('Movie 2'), findsOneWidget);
  });
}
