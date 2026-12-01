import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/i18n/strings.g.dart';
import 'package:plezy/providers/multi_server_provider.dart';
import 'package:plezy/screens/sessions_screen.dart';
import 'package:plezy/services/jellyfin_client.dart';
import 'package:plezy/services/multi_server_manager.dart';
import 'package:plezy/theme/mono_theme.dart';
import 'package:provider/provider.dart';

import '../test_helpers/backend_client_fixtures.dart';
import '../test_helpers/http_fixtures.dart';
import '../test_helpers/multi_server_fixtures.dart';

Map<String, dynamic> _playing({
  String id = 'sess-1',
  String user = 'xiaoya',
  String device = 'Living Room TV',
  String title = 'Pilot',
  String? series = 'The Show',
  bool paused = false,
  String playMethod = 'DirectPlay',
}) => {
  'Id': id,
  'UserName': user,
  'DeviceName': device,
  'Client': 'Findroid',
  'PlayMethod': playMethod,
  'PlayState': {'PositionTicks': 6000000000, 'IsPaused': paused},
  'NowPlayingItem': {
    'Id': 'item-$id',
    'Name': title,
    'Type': 'Episode',
    'SeriesName': ?series,
    'RunTimeTicks': 27000000000,
  },
};

void main() {
  setUp(() => LocaleSettings.setLocaleSync(AppLocale.en));

  Future<void> pumpSessions(
    WidgetTester tester,
    List<JellyfinClient> clients, {
    Duration interval = const Duration(seconds: 10),
  }) async {
    final manager = MultiServerManager();
    for (final client in clients) {
      manager.debugRegisterClientForTesting(client);
    }
    final provider = testMultiServerProvider(manager);
    addTearDown(() {
      provider.dispose();
      for (final client in clients) {
        client.close();
      }
    });

    await tester.pumpWidget(
      ChangeNotifierProvider<MultiServerProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: monoTheme(MonoPalette.dark),
          home: SessionsScreen(refreshInterval: interval),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('renders who is watching what, on which device', (tester) async {
    final client = testJellyfinClient(handler: (_) async => jsonResponse([_playing()]));
    await pumpSessions(tester, [client]);

    expect(find.text('Pilot'), findsOneWidget);
    expect(find.text('The Show'), findsOneWidget);
    expect(find.text('xiaoya · Living Room TV · Findroid'), findsOneWidget);
  });

  testWidgets('an empty house says so instead of showing a blank page', (tester) async {
    final client = testJellyfinClient(handler: (_) async => jsonResponse(<Object>[]));
    await pumpSessions(tester, [client]);

    expect(find.text(t.sessions.empty), findsOneWidget);
    expect(find.text(t.sessions.emptyHint), findsOneWidget);
  });

  testWidgets('marks a paused, transcoding session', (tester) async {
    final client = testJellyfinClient(
      handler: (_) async => jsonResponse([_playing(paused: true, playMethod: 'Transcode')]),
    );
    await pumpSessions(tester, [client]);

    expect(find.text(t.sessions.paused), findsOneWidget);
    expect(find.text(t.sessions.transcoding), findsOneWidget);
  });

  testWidgets('one unreachable server does not blank the servers that answered', (tester) async {
    final working = testJellyfinClient(
      connection: testJellyfinConnection(machineId: 'srv-ok', serverName: 'NAS'),
      handler: (_) async => jsonResponse([_playing()]),
    );
    final failing = testJellyfinClient(
      connection: testJellyfinConnection(machineId: 'srv-down', serverName: 'Backup'),
      handler: (_) async => jsonResponse({'error': 'boom'}, status: 500),
    );
    await pumpSessions(tester, [working, failing]);

    expect(find.text('Pilot'), findsOneWidget);
    expect(find.textContaining(t.sessions.loadFailed), findsOneWidget);
  });

  testWidgets('polls for fresh state while the page is open', (tester) async {
    var calls = 0;
    final client = testJellyfinClient(
      handler: (_) async {
        calls++;
        return jsonResponse(calls == 1 ? [_playing()] : <Object>[]);
      },
    );
    await pumpSessions(tester, [client], interval: const Duration(milliseconds: 100));
    expect(find.text('Pilot'), findsOneWidget);

    // A snapshot that silently ages is worse than none: after the stream ends
    // the row must go away without the user pulling to refresh.
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(calls, greaterThan(1));
    expect(find.text('Pilot'), findsNothing);
    expect(find.text(t.sessions.empty), findsOneWidget);
  });
}
