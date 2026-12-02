import '../media/media_hub.dart';
import '../media/media_item.dart';

/// How many recently watched titles the home row shows. The row is a short
/// "where was I" shelf, not a replacement for the server's library browser.
const int homeWatchHistoryLimit = 24;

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
/// An item with a non-zero resume offset is still Continue Watching, not
/// history. Putting it in both rows is what made the desktop home look like
/// it had duplicated itself.
MediaHub? buildWatchHistoryHub(
  Iterable<MediaItem> candidates, {
  required String title,
  Map<String, int> localPlayedAtMs = const {},
}) {
  final byKey = <String, ({int playedAt, MediaItem item})>{};

  for (final item in candidates) {
    // In-progress items belong to the Continue Watching row and the hero.
    if ((item.viewOffsetMs ?? 0) > 0) continue;

    final localAt =
        localPlayedAtMs[item.globalKey] ??
        (item.seriesGlobalKey == null ? null : localPlayedAtMs[item.seriesGlobalKey]);
    final localSeconds = localAt == null ? 0 : localAt ~/ 1000;
    final serverAt = item.lastViewedAt ?? 0;
    final playedAt = serverAt > localSeconds ? serverAt : localSeconds;
    if (playedAt <= 0) continue;

    final key = item.globalKey;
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
