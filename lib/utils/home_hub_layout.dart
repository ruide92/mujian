import '../media/media_hub.dart';

/// Stable identity for one home row, across polls, restarts and servers.
///
/// `identifier` is the backend's own name for the row (`home.continue`,
/// `library.<id>.recent`) and survives the server re-keying `id`; the server
/// prefix keeps two servers' identically-named rows apart.
String hubLayoutKey(MediaHub hub) => '${hub.serverId ?? ''}:${hub.identifier ?? hub.id}';

/// Apply the user's arrangement to the rows a server returned.
///
/// [order] is the arrangement (visible *and* hidden ids, in display order) and
/// [hidden] is the subset switched off. A row in neither list — one the server
/// started returning after the arrangement was written — keeps its place at the
/// end and stays visible, so a new row never disappears for someone who merely
/// reordered once.
///
/// Rows in [hidden] that the server no longer returns are simply not there to
/// drop, so a stale id is harmless; the editor prunes them on its next save.
List<MediaHub> applyHomeHubLayout(List<MediaHub> hubs, {required List<String> order, required List<String> hidden}) {
  if (order.isEmpty && hidden.isEmpty) return hubs;

  final hiddenSet = hidden.toSet();
  final rank = {for (var i = 0; i < order.length; i++) order[i]: i};

  final arranged = <(int rank, int index, MediaHub hub)>[];
  for (var i = 0; i < hubs.length; i++) {
    final hub = hubs[i];
    if (hiddenSet.contains(hubLayoutKey(hub))) continue;
    // Unknown rows sort after every arranged one, then keep server order.
    arranged.add((rank[hubLayoutKey(hub)] ?? order.length + i, i, hub));
  }

  arranged.sort((a, b) {
    final byRank = a.$1.compareTo(b.$1);
    return byRank != 0 ? byRank : a.$2.compareTo(b.$2);
  });
  return [for (final row in arranged) row.$3];
}

/// The rows the editor should list: everything the home currently knows,
/// arranged, with the hidden ones kept in place instead of dropped.
List<MediaHub> homeHubEditorRows(List<MediaHub> hubs, {required List<String> order}) =>
    applyHomeHubLayout(hubs, order: order, hidden: const []);
