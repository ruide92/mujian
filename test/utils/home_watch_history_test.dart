import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_hub.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/utils/home_watch_history.dart';

import '../test_helpers/media_items.dart';

void main() {
  final older = testMediaItem(id: 'older', title: 'Older', lastViewedAt: 1000);
  final newer = testMediaItem(id: 'newer', title: 'Newer', lastViewedAt: 3000);
  final unwatched = testMediaItem(id: 'unwatched', title: 'Unwatched');

  MediaHub? build(
    Iterable<MediaItem> items, {
    Map<String, int> local = const {},
    Iterable<MediaItem> continueWatching = const [],
  }) => buildWatchHistoryHub(
    items,
    title: 'Watch History',
    localPlayedAtMs: local,
    continueWatchingTitleKeys: continueWatchingTitleKeys(continueWatching),
  );

  test('no watched items means no row', () {
    expect(build([unwatched]), isNull);
  });

  test('recently watched items are newest first', () {
    final hub = build([older, newer, unwatched])!;

    expect(hub.id, 'watch_history');
    expect(hub.identifier, 'local.watch_history');
    expect(hub.items.map((item) => item.title).toList(), ['Newer', 'Older']);
  });

  test('device-local play time fills a missing server timestamp', () {
    final hub = build([unwatched], local: {unwatched.globalKey: 4_000_000})!;

    expect(hub.items.single.title, 'Unwatched');
  });

  test('resumable items stay in Continue Watching, not in history', () {
    final inProgress = testMediaItem(id: 'resume', title: 'Resume me', lastViewedAt: 5000, viewOffsetMs: 1800000);

    expect(build([inProgress]), isNull);
    expect(build([inProgress, older])!.items.map((item) => item.title).toList(), ['Older']);
  });

  test('the same item is not listed twice, newest timestamp wins', () {
    final earlierCopy = testMediaItem(id: 'newer', title: 'Stale copy', lastViewedAt: 2000);
    final hub = build([newer, earlierCopy])!;

    expect(hub.items, hasLength(1));
    expect(hub.items.single.title, 'Newer');
  });

  test('a show still in Continue Watching does not reappear by another episode', () {
    // Episode 2 is in progress (Continue Watching) while episode 1 finished.
    // Both point at the same poster, so the shelf must not show the show again.
    final inProgressEp2 = testMediaItem(
      id: 'show-1-ep2',
      kind: MediaKind.episode,
      title: 'Episode 2',
      grandparentId: 'show-1',
      viewOffsetMs: 600000,
      lastViewedAt: 9000,
    );
    final finishedEp1 = testMediaItem(
      id: 'show-1-ep1',
      kind: MediaKind.episode,
      title: 'Episode 1',
      grandparentId: 'show-1',
      lastViewedAt: 8000,
    );

    expect(build([inProgressEp2, finishedEp1], continueWatching: [inProgressEp2]), isNull);

    final otherShow = testMediaItem(
      id: 'show-2-ep1',
      kind: MediaKind.episode,
      title: 'Other',
      grandparentId: 'show-2',
      lastViewedAt: 7000,
    );
    final hub = build([inProgressEp2, finishedEp1, otherShow], continueWatching: [inProgressEp2])!;
    expect(hub.items.map((item) => item.title).toList(), ['Other']);
  });

  test('history keeps one entry per show, newest episode wins', () {
    final ep1 = testMediaItem(
      id: 's-ep1',
      kind: MediaKind.episode,
      title: 'E1',
      grandparentId: 's',
      lastViewedAt: 1000,
    );
    final ep3 = testMediaItem(
      id: 's-ep3',
      kind: MediaKind.episode,
      title: 'E3',
      grandparentId: 's',
      lastViewedAt: 3000,
    );

    final hub = build([ep1, ep3])!;
    expect(hub.items, hasLength(1));
    expect(hub.items.single.title, 'E3');
  });
}
