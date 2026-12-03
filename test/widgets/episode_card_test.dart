import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/database/app_database.dart';
import 'package:plezy/i18n/strings.g.dart';
import 'package:plezy/media/media_backend.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_part.dart';
import 'package:plezy/media/media_stream.dart';
import 'package:plezy/media/media_version.dart';
import 'package:plezy/providers/download_provider.dart';
import 'package:plezy/services/download_manager_service.dart';
import 'package:plezy/services/download_storage_service.dart';
import 'package:plezy/services/jellyfin_api_cache.dart';
import 'package:plezy/services/plex_api_cache.dart';
import 'package:plezy/services/settings_service.dart';
import 'package:plezy/theme/mono_theme.dart';
import 'package:plezy/utils/platform_detector.dart';
import 'package:plezy/widgets/collapsible_text.dart';
import 'package:plezy/widgets/episode_card.dart';
import 'package:plezy/widgets/media_progress_bar.dart';
import 'package:provider/provider.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    TvDetectionService.debugSetAppleTVOverride(false);
    LocaleSettings.setLocaleSync(AppLocale.en);
    await SettingsService.getInstance();
  });

  tearDown(() {
    TvDetectionService.debugSetAppleTVOverride(null);
  });

  testWidgets('overflowing summary stays in card semantics without an Expand label', (tester) async {
    final semantics = tester.ensureSemantics();
    const summary =
        'The expedition follows a careful team through an unfamiliar landscape while each discovery changes their plans.';
    final episode = testMediaItem(
      id: 'semantic_episode',
      backend: MediaBackend.jellyfin,
      kind: MediaKind.episode,
      title: 'A Difficult Crossing',
      index: 3,
      summary: summary,
      durationMs: 42 * 60 * 1000,
    );

    await _pumpEpisodeCard(tester, episode);

    final summaryText = tester.widget<Text>(
      find.descendant(of: find.byType(CollapsibleText), matching: find.byType(Text)).first,
    );
    expect(summaryText.textSpan, isNotNull);
    expect(summaryText.textSpan!.toPlainText(), isNot(summary));

    final semanticNodes = <SemanticsNode>[];
    void collectSemantics(SemanticsNode node) {
      semanticNodes.add(node);
      node.visitChildren((child) {
        collectSemantics(child);
        return true;
      });
    }

    collectSemantics(tester.binding.renderViews.single.owner!.semanticsOwner!.rootSemanticsNode!);
    final cardSemantics = semanticNodes.singleWhere((node) => node.label.contains('A Difficult Crossing'));
    expect(cardSemantics.label, contains('The expedition follows a careful team'));
    expect(cardSemantics.label, isNot(contains('Expand')));
    expect(cardSemantics.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    semantics.dispose();
  });

  testWidgets('shows file size alongside media quality labels', (tester) async {
    final episode = testMediaItem(
      id: 'sized_episode',
      backend: MediaBackend.plex,
      kind: MediaKind.episode,
      title: 'A Large Episode',
      index: 4,
      durationMs: 52 * 60 * 1000,
      mediaVersions: const [
        MediaVersion(
          id: 'source',
          videoResolution: '1080',
          parts: [
            MediaPart(
              id: 'part-1',
              sizeBytes: 1536 * 1024 * 1024,
              streams: [
                MediaStream(id: 'audio', kind: MediaStreamKind.audio, codec: 'eac3', channels: 6, selected: true),
              ],
            ),
          ],
        ),
      ],
    );

    await _pumpEpisodeCard(tester, episode);

    final metadataWrap = find.ancestor(of: find.text('1.50 GB'), matching: find.byType(Wrap));
    expect(metadataWrap, findsOneWidget);
    expect(find.descendant(of: metadataWrap, matching: find.text('EAC3 5.1')), findsOneWidget);
  });

  testWidgets('downloaded episode shows the resume progress bar', (tester) async {
    final episode = testMediaItem(
      id: 'resumable_episode',
      backend: MediaBackend.plex,
      kind: MediaKind.episode,
      title: 'Halfway There',
      index: 5,
      durationMs: 40 * 60 * 1000,
      viewOffsetMs: 20 * 60 * 1000,
    );

    await _pumpEpisodeCard(tester, episode);

    expect(find.byType(MediaProgressBar), findsOneWidget);
  });

  testWidgets('grid mode stacks the still above the title instead of beside it', (tester) async {
    final episode = testMediaItem(
      id: 'grid_episode',
      backend: MediaBackend.plex,
      kind: MediaKind.episode,
      title: 'A Wide Still',
      index: 2,
      durationMs: 45 * 60 * 1000,
    );

    await _pumpEpisodeCard(tester, episode, gridMode: true);

    final titleRect = tester.getRect(find.text('2. A Wide Still'));
    final stillRect = tester.getRect(find.byType(AspectRatio).first);
    // The still sits fully above the title: same horizontal band, higher on
    // screen. The row layout would put them side by side instead.
    expect(stillRect.bottom, lessThanOrEqualTo(titleRect.top));
    expect(stillRect.width, greaterThan(stillRect.height));
  });

  testWidgets('grid mode drops the synopsis to stay a scannable tile', (tester) async {
    // Density contract: the season grid shows several episodes at once, so a
    // tile carries a picture, a title and a meta line — no body copy. The
    // synopsis under every still is what made a five-across grid read like a
    // two-episode screen; the row layout still shows it.
    final summary = 'A synopsis long enough that two lines of it would double the tile height.';
    final episode = testMediaItem(
      id: 'dense_grid_episode',
      backend: MediaBackend.plex,
      kind: MediaKind.episode,
      title: 'Dense Tile',
      index: 3,
      summary: summary,
      durationMs: 44 * 60 * 1000,
    );

    await _pumpEpisodeCard(tester, episode, gridMode: true);

    expect(find.text(summary), findsNothing);
    expect(find.text('3. Dense Tile'), findsOneWidget);
    final cardHeight = tester.getSize(find.byType(EpisodeCard)).height;
    final stillHeight = tester.getSize(find.byType(AspectRatio).first).height;
    // Caption band stays within a title + one meta line.
    expect(cardHeight - stillHeight, lessThan(60));
  });

  testWidgets('grid mode clamps the meta to one line so a row of tiles aligns', (tester) async {
    // Tiles in a row are laid out with CrossAxisAlignment.start and no fixed
    // height. An episode carrying more metadata than its neighbours (this one
    // has a size label and a quality label) used to wrap onto a second line,
    // grow its own tile and pull the whole row out of alignment.
    final episode = testMediaItem(
      id: 'heavy_meta_episode',
      backend: MediaBackend.plex,
      kind: MediaKind.episode,
      title: 'Heavily Tagged Tile',
      index: 7,
      durationMs: 48 * 60 * 1000,
      mediaVersions: const [
        MediaVersion(
          id: 'source',
          videoResolution: '1080',
          parts: [
            MediaPart(
              id: 'part-1',
              sizeBytes: 1960 * 1024 * 1024,
              streams: [
                MediaStream(id: 'audio', kind: MediaStreamKind.audio, codec: 'aac', channels: 6, selected: true),
              ],
            ),
          ],
        ),
      ],
    );

    await _pumpEpisodeCard(tester, episode, gridMode: true);

    final meta = tester.widget<Text>(
      find.ancestor(of: find.text('1.91 GB'), matching: find.byWidgetPredicate((w) => w is Text && w.textSpan != null)),
    );
    expect(meta.maxLines, 1);
    expect(meta.overflow, TextOverflow.ellipsis);

    final cardHeight = tester.getSize(find.byType(EpisodeCard)).height;
    final stillHeight = tester.getSize(find.byType(AspectRatio).first).height;
    // Caption band stays a title plus exactly one meta line, size label and all.
    expect(cardHeight - stillHeight, lessThan(60));
  });
}

Future<void> _pumpEpisodeCard(WidgetTester tester, MediaItem episode, {bool gridMode = false}) async {
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  PlexApiCache.initialize(db);
  JellyfinApiCache.initialize(db);
  final downloadManager = DownloadManagerService(
    database: db,
    storageService: DownloadStorageService.instance,
    clientResolver: (serverId, {clientScopeId}) => null,
  );
  downloadManager.recoveryFuture = Future<void>.value();
  final downloadProvider = DownloadProvider.forTesting(downloadManager: downloadManager, database: db);
  await downloadProvider.ensureInitialized();
  addTearDown(() async {
    downloadProvider.dispose();
    downloadManager.dispose();
    await db.close();
  });

  await tester.pumpWidget(
    TranslationProvider(
      child: ChangeNotifierProvider<DownloadProvider>.value(
        value: downloadProvider,
        child: MaterialApp(
          theme: monoTheme(MonoPalette.dark),
          home: Scaffold(
            body: SizedBox(
              width: 360,
              child: EpisodeCard(episode: episode, isOffline: true, gridMode: gridMode, onTap: () {}),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}
