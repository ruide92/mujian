import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/utils/home_recommendations.dart';

import '../test_helpers/media_items.dart';

void main() {
  // A fixed morning, so the day-salted rotation is deterministic in tests.
  final now = DateTime(2026, 12, 2, 9, 30);

  /// A fresh, well-rated, never-played film — the shape a hero wants.
  MediaItem film(
    String id, {
    double? rating,
    int? year,
    int? addedAt,
    String? artPath = '',
    bool withArt = true,
    MediaKind kind = MediaKind.movie,
    int? viewOffsetMs,
    int? viewCount,
    int? lastViewedAt,
    String? grandparentId,
  }) => testMediaItem(
    id: id,
    title: id,
    kind: kind,
    rating: rating,
    year: year,
    addedAt: addedAt,
    artPath: withArt ? (artPath == '' ? '/art/$id.jpg' : artPath) : null,
    viewOffsetMs: viewOffsetMs,
    viewCount: viewCount,
    lastViewedAt: lastViewedAt,
    grandparentId: grandparentId,
  );

  List<String> titles(List<MediaItem> items) => [for (final item in items) item.title!];

  group('candidate filtering', () {
    test('a fully watched title is never recommended', () {
      final items = [film('seen', rating: 9.5, viewCount: 1), film('unseen', rating: 6)];

      expect(titles(buildHomeRecommendations(items, now: now)), ['unseen']);
    });

    test('a title with a resume offset belongs to Continue Watching, not the hero', () {
      final items = [film('resumed', rating: 9.5, viewOffsetMs: 600000), film('unseen', rating: 6)];

      expect(titles(buildHomeRecommendations(items, now: now)), ['unseen']);
    });

    test('a title already on a home row is not pitched again', () {
      final items = [film('on-a-row', rating: 9.5), film('unseen', rating: 6)];

      final picked = buildHomeRecommendations(
        items,
        now: now,
        watchedTitleKeys: {film('on-a-row', rating: 9.5).globalKey},
      );

      expect(titles(picked), ['unseen']);
    });

    test('only films and series are recommendable', () {
      final items = [
        film('episode', kind: MediaKind.episode, rating: 9.9, grandparentId: 'show-1'),
        film('album', kind: MediaKind.album, rating: 9.9),
        film('movie', rating: 6),
      ];

      expect(titles(buildHomeRecommendations(items, now: now)), ['movie']);
    });

    test('a title with no backdrop is skipped — the hero would render a blank block', () {
      final items = [film('no-art', rating: 9.9, withArt: false), film('with-art', rating: 6)];

      expect(titles(buildHomeRecommendations(items, now: now)), ['with-art']);
    });

    test('an entirely consumed library yields nothing, so callers can fall back', () {
      final items = [
        film('a', rating: 9, viewCount: 2),
        film('b', rating: 8, viewOffsetMs: 1000),
      ];

      expect(buildHomeRecommendations(items, now: now), isEmpty);
    });

    test('the same series from two libraries appears once', () {
      final copyA = film('show-1', rating: 8, kind: MediaKind.show, addedAt: now.millisecondsSinceEpoch ~/ 1000);
      final copyB = film('show-1', rating: 8, kind: MediaKind.show);

      expect(buildHomeRecommendations([copyA, copyB], now: now), hasLength(1));
    });
  });

  group('ranking', () {
    test('a better-rated title outranks a weaker one', () {
      // The rating gap (0.5 of the 0..1 quality term, weighted 0.55) is wider
      // than the whole rotation term, so the daily salt cannot flip it.
      final items = [film('weak', rating: 2), film('strong', rating: 9)];

      expect(titles(buildHomeRecommendations(items, now: now)).first, 'strong');
    });

    test('a newly added title outranks a stale one of equal quality', () {
      final justAdded = now.subtract(const Duration(days: 1)).millisecondsSinceEpoch ~/ 1000;
      final longAgo = now.subtract(const Duration(days: 900)).millisecondsSinceEpoch ~/ 1000;
      final items = [
        film('stale', rating: 7, year: 1990, addedAt: longAgo),
        film('fresh', rating: 7, year: 1990, addedAt: justAdded),
      ];

      expect(titles(buildHomeRecommendations(items, now: now)).first, 'fresh');
    });

    test('the limit is honoured', () {
      final items = [for (var i = 0; i < 20; i++) film('m$i', rating: 5 + i / 10)];

      expect(buildHomeRecommendations(items, now: now, limit: 3), hasLength(3));
      expect(buildHomeRecommendations(items, now: now, limit: 0), isEmpty);
    });
  });

  group('daily rotation', () {
    test('the same day produces the same shelf', () {
      final items = [for (var i = 0; i < 6; i++) film('m$i', rating: 7)];

      expect(
        titles(buildHomeRecommendations(items, now: now)),
        titles(buildHomeRecommendations(items, now: now.add(const Duration(hours: 5)))),
      );
    });

    test('the shelf actually reshuffles across days', () {
      final items = [for (var i = 0; i < 6; i++) film('m$i', rating: 7)];

      final orders = <String>{};
      for (var day = 0; day < 10; day++) {
        orders.add(titles(buildHomeRecommendations(items, now: now.add(Duration(days: day)))).join('|'));
      }

      // Everything is equally rated and equally old, so the salt is the only
      // thing moving the order — it has to move it.
      expect(orders.length, greaterThan(1));
    });

    test('the rotation seed is stable per (title, day) and differs across days', () {
      expect(homeRecommendationRotationSeed('plex:show/42', 100), homeRecommendationRotationSeed('plex:show/42', 100));
      expect(homeRecommendationRotationSeed('plex:show/42', 100), inInclusiveRange(0.0, 1.0));
      expect(
        homeRecommendationRotationSeed('plex:show/42', 100),
        isNot(homeRecommendationRotationSeed('plex:show/42', 101)),
      );
    });

    test('day index advances one per local day', () {
      expect(
        homeRecommendationDayIndex(now.add(const Duration(days: 1))) - homeRecommendationDayIndex(now),
        1,
      );
    });
  });

  group('scoreHomeRecommendation', () {
    test('an unrated title still scores above zero', () {
      final score = scoreHomeRecommendation(film('unrated'), now: now, rotationSeed: 0.5);

      expect(score, greaterThan(0));
      expect(score, lessThan(1));
    });

    test('a top-rated brand-new release scores higher than a stale unrated one', () {
      final strong = scoreHomeRecommendation(
        film('strong', rating: 9.4, year: now.year, addedAt: now.millisecondsSinceEpoch ~/ 1000),
        now: now,
        rotationSeed: 0.5,
      );
      final weak = scoreHomeRecommendation(
        film('weak', year: 1975, addedAt: now.subtract(const Duration(days: 2000)).millisecondsSinceEpoch ~/ 1000),
        now: now,
        rotationSeed: 0.5,
      );

      expect(strong, greaterThan(weak));
    });

    test('the score stays inside 0..1 at the extremes', () {
      final best = scoreHomeRecommendation(
        film('best', rating: 10, year: now.year, addedAt: now.millisecondsSinceEpoch ~/ 1000),
        now: now,
        rotationSeed: 1,
      );
      final worst = scoreHomeRecommendation(film('worst', rating: 0, year: 1901), now: now, rotationSeed: 0);

      expect(best, lessThanOrEqualTo(1.0));
      expect(worst, greaterThanOrEqualTo(0.0));
    });
  });
}
