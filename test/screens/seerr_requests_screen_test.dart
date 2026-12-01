import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:plezy/i18n/strings.g.dart';
import 'package:plezy/models/seerr/seerr_session.dart';
import 'package:plezy/providers/seerr_account_provider.dart';
import 'package:plezy/screens/seerr_requests_screen.dart';
import 'package:plezy/screens/settings/seerr_settings_screen.dart';
import 'package:plezy/services/seerr/seerr_client.dart';
import 'package:plezy/theme/mono_theme.dart';
import 'package:provider/provider.dart';

SeerrSession _session() => const SeerrSession(
  baseUrl: 'https://seerr.example.com',
  method: SeerrAuthMethod.jellyfin,
  identifier: 'alice',
  secret: 'hunter2',
  cookie: 'cookie',
  userId: 7,
  permissions: 2,
  displayName: 'Alice',
  instanceLabel: 'Seerr',
  createdAt: 0,
);

http.Response _json(Object body, {int status = 200}) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

Map<String, dynamic> _row({int id = 11, String title = 'Dune: Part Two', int status = 2, String mediaType = 'movie'}) =>
    {
      'id': id,
      'status': status,
      'media': {'mediaType': mediaType, 'title': title, 'name': title},
      'seasons': mediaType == 'tv'
          ? [
              {'seasonNumber': 1},
              {'seasonNumber': 2},
            ]
          : [],
      'requestedBy': {'id': 7, 'displayName': 'Alice'},
      'createdAt': '2026-11-20T10:00:00',
    };

class _StubAccount extends SeerrAccountProvider {
  _StubAccount(this.client, {this._session}) : super();

  final SeerrClient client;
  final SeerrSession? _session;

  @override
  SeerrClient? get catalogClient => client;

  @override
  SeerrSession? get session => _session;
}

void main() {
  setUp(() => LocaleSettings.setLocaleSync(AppLocale.en));

  Future<SeerrClient> clientFor(http.Client Function() factory) =>
      Future.value(SeerrClient(_session(), onSessionInvalidated: () {}, httpClient: factory()));

  Future<void> pumpScreen(WidgetTester tester, SeerrClient client, {SeerrSession? session}) async {
    final account = _StubAccount(client, session: session);
    addTearDown(() {
      account.dispose();
      client.dispose();
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<SeerrAccountProvider>.value(
        value: account,
        child: MaterialApp(theme: monoTheme(MonoPalette.dark), home: const SeerrRequestsScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('shows this account\'s requests with their status', (tester) async {
    final queries = <Uri>[];
    final client = await clientFor(
      () => MockClient((request) async {
        queries.add(request.url);
        return _json({
          'results': [_row(status: 2)],
          'pageInfo': {'total': 1, 'pages': 1},
        });
      }),
    );
    await pumpScreen(tester, client);

    expect(find.text('Dune: Part Two'), findsOneWidget);
    expect(find.text(t.seerr.requestStatusApproved), findsOneWidget);
    expect(find.textContaining('Alice'), findsOneWidget);
    expect(queries, hasLength(1));
    expect(queries.single.path, '/api/v1/request');
    expect(queries.single.queryParameters['requestedBy'], '7');
  });

  testWidgets('renders seasons and status for a TV request', (tester) async {
    final client = await clientFor(
      () => MockClient(
        (_) async => _json({
          'results': [_row(id: 12, title: 'Severance', status: 1, mediaType: 'tv')],
          'pageInfo': {'total': 1, 'pages': 1},
        }),
      ),
    );
    await pumpScreen(tester, client);

    expect(find.text('Severance'), findsOneWidget);
    expect(find.text(t.seerr.requestStatusPending), findsOneWidget);
    expect(find.textContaining(t.seerr.requestsSeasons(seasons: '1、2')), findsOneWidget);
  });

  testWidgets('an account with no requests sees a real empty state', (tester) async {
    final client = await clientFor(
      () => MockClient(
        (_) async => _json({
          'results': [],
          'pageInfo': {'total': 0, 'pages': 0},
        }),
      ),
    );
    await pumpScreen(tester, client);

    expect(find.text(t.seerr.requestsEmpty), findsOneWidget);
    expect(find.text(t.seerr.requestsEmptyHint), findsOneWidget);
  });

  testWidgets('load more appends instead of replacing the first page', (tester) async {
    final skips = <String?>[];
    final client = await clientFor(
      () => MockClient((request) async {
        skips.add(request.url.queryParameters['skip']);
        final secondPage = request.url.queryParameters['skip'] == '20';
        return _json({
          'results': [secondPage ? _row(id: 22, title: 'Arrival', status: 5) : _row(status: 2)],
          'pageInfo': {'total': 2, 'pages': 2},
        });
      }),
    );
    await pumpScreen(tester, client);

    expect(find.text('Dune: Part Two'), findsOneWidget);
    await tester.tap(find.byType(OutlinedButton));
    await tester.pumpAndSettle();

    expect(skips, ['0', '20']);
    expect(find.text('Dune: Part Two'), findsOneWidget);
    expect(find.text('Arrival'), findsOneWidget);
    expect(find.text(t.seerr.requestStatusCompleted), findsOneWidget);
  });

  testWidgets('a failed refresh keeps the rows already on screen', (tester) async {
    var calls = 0;
    final client = await clientFor(
      () => MockClient((_) async {
        calls++;
        if (calls == 1) {
          return _json({
            'results': [_row(status: 2)],
            'pageInfo': {'total': 1, 'pages': 1},
          });
        }
        return _json({'error': 'offline'}, status: 500);
      }),
    );
    await pumpScreen(tester, client);

    await tester.tap(find.byTooltip(t.common.refresh));
    await tester.pumpAndSettle();

    expect(calls, 2);
    expect(find.text('Dune: Part Two'), findsOneWidget);
    expect(find.text(t.seerr.requestsListLoadFailed), findsOneWidget);
  });

  testWidgets('connected Seerr settings opens My requests', (tester) async {
    final client = await clientFor(
      () => MockClient(
        (_) async => _json({
          'results': [],
          'pageInfo': {'total': 0, 'pages': 0},
        }),
      ),
    );
    final account = _StubAccount(client, session: _session());
    addTearDown(() {
      account.dispose();
      client.dispose();
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<SeerrAccountProvider>.value(
        value: account,
        child: MaterialApp(theme: monoTheme(MonoPalette.dark), home: const SeerrSettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(t.seerr.requests));
    await tester.pumpAndSettle();

    expect(find.byType(SeerrRequestsScreen), findsOneWidget);
  });
}
