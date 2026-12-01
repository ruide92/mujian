import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/utils/search_history.dart';

void main() {
  group('withSearchQuery', () {
    test('puts the newest query first', () {
      expect(withSearchQuery(['b', 'a'], 'c'), ['c', 'b', 'a']);
    });

    test('moves a repeat to the front instead of duplicating it', () {
      expect(withSearchQuery(['b', 'a'], 'a'), ['a', 'b']);
    });

    test('matches case-insensitively and keeps the newest spelling', () {
      expect(withSearchQuery(['Dune'], 'dune'), ['dune']);
    });

    test('ignores blank queries', () {
      // Clearing the field is not a search.
      expect(withSearchQuery(['a'], '   '), ['a']);
      expect(withSearchQuery(const [], ''), isEmpty);
    });

    test('trims what it records', () {
      expect(withSearchQuery(const [], '  dune  '), ['dune']);
    });

    test('caps the list at the limit, dropping the oldest', () {
      final full = [for (var i = 0; i < searchHistoryLimit; i++) 'q$i'];
      final next = withSearchQuery(full, 'newest');
      expect(next.length, searchHistoryLimit);
      expect(next.first, 'newest');
      expect(next.contains('q${searchHistoryLimit - 1}'), isFalse);
    });
  });
}
