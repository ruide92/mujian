import 'dart:math' as math;

import '../media/media_item.dart';
import '../media/media_kind.dart';

/// How many titles the hero carousel rotates through.
///
/// Eight is the point where the dots stop being a progress cue and start being
/// a scroller; the shelf keeps refreshing daily, so a short list still feels
/// like it has depth.
const int homeRecommendationLimit = 8;

/// Weight of each signal in a candidate's score. They sum to 1.
///
/// Quality dominates because "推荐" means "worth your evening", not "recently
/// copied into the library". Freshness keeps the shelf from fossilising around
/// the same two classics, and the rotation term is what actually makes today
/// differ from yesterday once both of those have settled.
const double _qualityWeight = 0.55;
const double _freshnessWeight = 0.30;
const double _rotationWeight = 0.15;

/// Days over which a freshly added title's freshness bonus halves away.
const double _freshnessHalfLifeDays = 45;

/// A score for a title the user has never played, in the 0..1 band.
///
/// Every signal is normalised before weighting so no single one can swamp the
/// others: an unrated title is not punished into oblivion, and a ten-year-old
/// film with a 9.0 is still a better pitch than a mediocre show added an hour
/// ago.
double scoreHomeRecommendation(
  MediaItem item, {
  required DateTime now,
  required double rotationSeed,
}) {
  final quality = _normalizedRating(item);
  final freshness = _freshness(item, now);
  final rotation = rotationSeed.clamp(0.0, 1.0);
  return (_qualityWeight * quality) + (_freshnessWeight * freshness) + (_rotationWeight * rotation);
}

/// The headline score on a 0..1 scale, or a neutral prior when the server
/// never rated the title.
///
/// [MediaItem.rating] is already normalised to 0-10 by both mappers. The
/// per-source list is only consulted when the headline is missing, which
/// happens for Jellyfin libraries whose metadata agent skipped the community
/// rating but kept, say, an IMDb one.
double _normalizedRating(MediaItem item) {
  final headline = item.rating;
  if (headline != null && headline > 0) return (headline / 10).clamp(0.0, 1.0);

  var best = 0.0;
  for (final source in item.ratings ?? const []) {
    if (source.value > best) best = source.value;
  }
  if (best > 0) return (best / 10).clamp(0.0, 1.0);

  // Nothing to go on. Sit slightly below the middle so a genuinely rated
  // title outranks it without erasing it — an unrated import is often just a
  // title the metadata agent has not reached yet.
  return 0.45;
}

/// How new the title feels, in the same 0..1 band.
///
/// Two clocks, because a library has two kinds of new: a 1994 film added
/// yesterday (new *to you*) and this year's release added a while ago (new
/// *in the world*). The stronger of the two wins, so either kind of new can
/// carry an item in.
double _freshness(MediaItem item, DateTime now) {
  final added = item.addedAt;
  final release = item.year;

  var byAddition = 0.0;
  if (added != null && added > 0) {
    final addedAt = DateTime.fromMillisecondsSinceEpoch(added * 1000);
    byAddition = _halfLife(now.difference(addedAt).inHours / 24);
  }

  var byRelease = 0.0;
  if (release != null && release > 1900) {
    final age = now.year - release;
    // A same-year release counts as fully fresh; each older year sheds a
    // little. Twelve years and beyond is background catalogue.
    byRelease = age <= 0 ? 1.0 : (1 - (age / 12)).clamp(0.0, 1.0);
  }

  return math.max(byAddition, byRelease);
}

double _halfLife(double ageInDays) {
  if (ageInDays <= 0) return 1.0;
  return math.pow(0.5, ageInDays / _freshnessHalfLifeDays).toDouble().clamp(0.0, 1.0);
}

/// A stable 0..1 value per (title, day).
///
/// Deterministic on purpose: the hero must not reshuffle while the user is
/// looking at it, and a rebuild must not change the order. It changes only
/// when [dayIndex] rolls over, which is what gives the shelf its daily
/// refresh without any server round trip.
double homeRecommendationRotationSeed(String titleKey, int dayIndex) {
  // FNV-1a over the key salted with the day, then a murmur3 finaliser.
  //
  // The finaliser is not decoration: FNV alone only touches the lowest bits
  // for the trailing characters, which here are the day digits. Consecutive
  // days then differ by ~0.0001 and the shelf never actually rotates. fmix32
  // spreads the change over the whole word.
  var hash = 0x811c9dc5;
  final input = '$titleKey#$dayIndex';
  for (var i = 0; i < input.length; i++) {
    hash ^= input.codeUnitAt(i) & 0xff;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  hash ^= hash >> 16;
  hash = (hash * 0x85ebca6b) & 0xffffffff;
  hash ^= hash >> 13;
  hash = (hash * 0xc2b2ae35) & 0xffffffff;
  hash ^= hash >> 16;

  return (hash & 0xffffff) / 0xffffff;
}

/// Days since the epoch, in the device's local time. The unit the rotation
/// seed and any "refreshed today" bookkeeping share.
int homeRecommendationDayIndex(DateTime now) {
  final local = now.toLocal();
  return DateTime(local.year, local.month, local.day).millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
}

/// The identifier a title is recommended by: the series for episodes,
/// the item itself otherwise.
String homeRecommendationTitleKey(MediaItem item) => item.seriesGlobalKey ?? item.globalKey;

/// Pick the hero shelf: titles from [candidates] the user has not started,
/// best first.
///
/// [watchedTitleKeys] carries what the home rows know the user has touched —
/// Continue Watching and Watch History — so a show that is already on a shelf
/// is not simultaneously pitched as a discovery. Anything with a resume offset
/// or a view count is excluded by its own user data regardless.
///
/// The pool is the items the home already loaded; nothing is fetched. An
/// empty result is a normal state (a brand-new library, or a library the user
/// has finished) and callers fall back to Continue Watching.
List<MediaItem> buildHomeRecommendations(
  Iterable<MediaItem> candidates, {
  Set<String> watchedTitleKeys = const {},
  required DateTime now,
  int limit = homeRecommendationLimit,
}) {
  if (limit <= 0) return const [];

  final dayIndex = homeRecommendationDayIndex(now);
  final best = <String, ({double score, MediaItem item})>{};

  for (final item in candidates) {
    if (!_isRecommendableKind(item.kind)) continue;
    if (_isConsumed(item)) continue;

    final key = homeRecommendationTitleKey(item);
    if (watchedTitleKeys.contains(key)) continue;

    // A hero with no backdrop renders as a flat colour block behind the
    // title — worse than not offering the title at all.
    if (item.heroArtCandidates(containerAspectRatio: 16 / 9).isEmpty) continue;

    final score = scoreHomeRecommendation(
      item,
      now: now,
      rotationSeed: homeRecommendationRotationSeed(key, dayIndex),
    );
    final previous = best[key];
    // Same title from two libraries, or a movie the user owns twice: keep the
    // better-presented copy.
    if (previous == null || score > previous.score) {
      best[key] = (score: score, item: item);
    }
  }

  if (best.isEmpty) return const [];

  final ranked = best.values.toList()..sort((a, b) => b.score.compareTo(a.score));
  return [for (final entry in ranked.take(limit)) entry.item];
}

bool _isRecommendableKind(MediaKind kind) => kind == MediaKind.movie || kind == MediaKind.show;

/// Whether the user has already engaged with this item, by its own user data.
///
/// A show with one episode played is not a discovery either — the next thing
/// the user wants from it is the *next episode*, which is Continue Watching's
/// job, not the hero's.
bool _isConsumed(MediaItem item) {
  if ((item.viewOffsetMs ?? 0) > 0) return true;
  if ((item.viewCount ?? 0) > 0) return true;
  if (item.isWatched) return true;
  if (item.isPartiallyWatched) return true;
  if (item.lastViewedAt != null && item.lastViewedAt! > 0) return true;
  return false;
}
