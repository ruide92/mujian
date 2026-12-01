/// How many queries the search screen remembers.
///
/// Ten fits on one screen as chips; longer lists stop being "recent" and start
/// being a history feature nobody asked for.
const int searchHistoryLimit = 10;

/// [history] with [query] moved to the front.
///
/// Matching is case-insensitive and the newest spelling wins, so searching
/// "dune" after "Dune" leaves one entry rather than two near-duplicates. Blank
/// queries are not recorded: a cleared field is not a search.
List<String> withSearchQuery(List<String> history, String query, {int limit = searchHistoryLimit}) {
  final trimmed = query.trim();
  if (trimmed.isEmpty) return history;

  final folded = trimmed.toLowerCase();
  return [
    trimmed,
    for (final entry in history)
      if (entry.toLowerCase() != folded) entry,
  ].take(limit).toList();
}
