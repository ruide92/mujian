import '../media/media_hub.dart';
import '../media/media_item.dart';

/// How many recently watched titles the home row shows. The row is a short
/// "where was I" shelf, not a replacement for the server's library browser.
const int homeWatchHistoryLimit = 24;

/// The key that identifies a title on the shelf: the series for episodes and
/// seasons, the item itself for movies and shows.
///
/// Deduping by the item key alone let one show appear twice — episode 2 still
/// in Continue Watching and episode 1 already finished both point at the same
/// poster, so the shelf looked like it had duplicated itself.
String _titleKey(MediaItem item) => item.seriesGlobalKey ?? item.globalKey;

/// Build the home's Watch History row from items the home already has.
///
/// Both dialects put a last-played timestamp on their items (Jellyfin
/// `UserData.LastPlayedDate`, Plex `lastViewedAt`); the device-local history
/// fills the gap when a server omits it for an item we played here. Timestamps
/// from [localPlayedAtMs] are converted to the seconds used by [MediaItem].
///
/// Nothing is fetched here: a history row that needed a round trip per item
/// would be the slowest thing on the first screen. Items the current rows do
/// not carry simply are not in the shelf yet.
///
/// Two rules keep the shelf distinct from Continue Watching:
///
/// 1. An item with a resume offset is still in progress and belongs only to
///    Continue Watching.
/// 2. A title already represented in Continue Watching is skipped entirely,
///    even by a different episode. The user sees one poster per show; showing
///    that poster in both rows reads as a bug no matter which episodes differ.
MediaHub? buildWatchHistoryHub(
  Iterable<MediaItem> candidates, {
  required String title,
  Map<String, int> localPlayedAtMs = const {},
  Set<String> continueWatchingTitleKeys = const {},
}) {
  final byKey = <String, ({int playedAt, MediaItem item})>{};

  for (final item in candidates) {
    // In-progress items belong to the Continue Watching row and the hero.
    if ((item.viewOffsetMs ?? 0) > 0) continue;

    final key = _titleKey(item);
    // The show is still on the resume shelf; its history would be the same
    // poster the user just saw one row above.
    if (continueWatchingTitleKeys.contains(key)) continue;

    final localAt =
        localPlayedAtMs[item.globalKey] ??
        (item.seriesGlobalKey == null ? null : localPlayedAtMs[item.seriesGlobalKey]);
    final localSeconds = localAt == null ? 0 : localAt ~/ 1000;
    final serverAt = item.lastViewedAt ?? 0;
    final playedAt = serverAt > localSeconds ? serverAt : localSeconds;
    if (playedAt <= 0) continue;

    final previous = byKey[key];
    if (previous == null || playedAt > previous.playedAt) {
      byKey[key] = (playedAt: playedAt, item: item);
    }
  }

  if (byKey.isEmpty) return null;

  final ranked = byKey.values.toList()..sort((a, b) => b.playedAt.compareTo(a.playedAt));
  return MediaHub(
    id: 'watch_history',
    identifier: 'local.watch_history',
    title: title,
    type: 'mixed',
    items: [for (final entry in ranked.take(homeWatchHistoryLimit)) entry.item],
    size: ranked.length,
  );
}

/// The title keys currently on the Continue Watching shelf, for
/// [buildWatchHistoryHub].
Set<String> continueWatchingTitleKeys(Iterable<MediaItem> onDeck) => {for (final item in onDeck) _titleKey(item)};
