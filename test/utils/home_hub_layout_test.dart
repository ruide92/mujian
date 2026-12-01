import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_hub.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/utils/home_hub_layout.dart';

import '../test_helpers/media_items.dart';

MediaHub _hub(String identifier, {String? serverId = 'srv-1', String? title, List<String> itemIds = const ['a']}) =>
    MediaHub(
      id: 'raw-$identifier',
      identifier: identifier,
      title: title ?? identifier,
      type: 'mixed',
      serverId: serverId,
      items: [for (final id in itemIds) testMediaItem(id: id, kind: MediaKind.movie)],
    );

List<String> _keys(List<MediaHub> hubs) => [for (final hub in hubs) hub.identifier!];

void main() {
  group('hubLayoutKey', () {
    test('namespaces the backend identifier by server', () {
      // Two servers can both call a row `home.continue`; arranging one must not
      // arrange the other.
      expect(hubLayoutKey(_hub('home.continue')), 'srv-1:home.continue');
      expect(hubLayoutKey(_hub('home.continue', serverId: 'srv-2')), 'srv-2:home.continue');
    });

    test('falls back to the opaque id when the backend names no identifier', () {
      const hub = MediaHub(id: 'raw-key', title: 'Row', type: 'mixed', items: []);
      expect(hubLayoutKey(hub), ':raw-key');
    });
  });

  group('applyHomeHubLayout', () {
    test('an untouched home keeps the server list, untouched', () {
      final hubs = [_hub('a'), _hub('b')];
      // Identity matters: the home screen and the TV rail key caches off it.
      expect(identical(applyHomeHubLayout(hubs, order: const [], hidden: const []), hubs), isTrue);
    });

    test('orders by the user arrangement', () {
      final hubs = [_hub('a'), _hub('b'), _hub('c')];
      final arranged = applyHomeHubLayout(hubs, order: const ['srv-1:c', 'srv-1:a', 'srv-1:b'], hidden: const []);
      expect(_keys(arranged), ['c', 'a', 'b']);
    });

    test('drops hidden rows', () {
      final hubs = [_hub('a'), _hub('b')];
      final arranged = applyHomeHubLayout(hubs, order: const ['srv-1:a', 'srv-1:b'], hidden: const ['srv-1:a']);
      expect(_keys(arranged), ['b']);
    });

    test('a row the arrangement never saw lands last, still visible', () {
      // The important one: a row a server starts returning after the user
      // reordered must not be swallowed by a list written before it existed.
      final hubs = [_hub('new'), _hub('a'), _hub('b')];
      final arranged = applyHomeHubLayout(hubs, order: const ['srv-1:b', 'srv-1:a'], hidden: const ['srv-1:b']);
      expect(_keys(arranged), ['a', 'new']);
    });

    test('an identity from another server is not matched', () {
      final hubs = [_hub('a', serverId: 'srv-1'), _hub('a', serverId: 'srv-2')];
      final arranged = applyHomeHubLayout(hubs, order: const ['srv-2:a', 'srv-1:a'], hidden: const ['srv-1:a']);
      expect([for (final hub in arranged) hub.serverId], ['srv-2']);
    });

    test('a stale id in the arrangement is simply ignored', () {
      final hubs = [_hub('a')];
      final arranged = applyHomeHubLayout(
        hubs,
        order: const ['srv-1:gone', 'srv-1:a'],
        hidden: const ['srv-1:also-gone'],
      );
      expect(_keys(arranged), ['a']);
    });
  });

  group('homeHubEditorRows', () {
    test('keeps hidden rows in place so they can be switched back on', () {
      final hubs = [_hub('a'), _hub('b')];
      final rows = homeHubEditorRows(hubs, order: const ['srv-1:b', 'srv-1:a']);
      expect(_keys(rows), ['b', 'a']);
    });
  });
}
