import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_hub.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/utils/home_watch_history.dart';

import '../test_helpers/media_items.dart';

void main() {
  final older = testMediaItem(id: 'older', title: 'Older', lastViewedAt: 1000);
  final newer = testMediaItem(id: 'newer', title: 'Newer', lastViewedAt: 3000);
  final unwatched = testMediaItem(id: 'unwatched', title: 'Unwatched');

  MediaHub? build(Iterable<MediaItem> items, {Map<String, int> local = const {}}) =>
      buildWatchHistoryHub(items, title: 'Watch History', localPlayedAtMs: local);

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
}
