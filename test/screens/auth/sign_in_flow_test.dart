import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:plezy/connection/connection_registry.dart';
import 'package:plezy/database/app_database.dart';
import 'package:plezy/i18n/strings.g.dart';
import 'package:plezy/media/media_browser_dialect.dart';
import 'package:plezy/profiles/active_profile_binder.dart';
import 'package:plezy/profiles/active_profile_provider.dart';
import 'package:plezy/profiles/plex_home_service.dart';
import 'package:plezy/profiles/profile_connection_registry.dart';
import 'package:plezy/profiles/profile_registry.dart';
import 'package:plezy/providers/multi_server_provider.dart';
import 'package:plezy/screens/auth/server_sign_in_screen.dart';
import 'package:plezy/screens/auth_screen.dart';
import 'package:plezy/services/credential_vault.dart';
import 'package:plezy/services/jellyfin_auth_service.dart';
import 'package:plezy/services/jellyfin_lan_discovery_service.dart';
import 'package:plezy/services/multi_server_manager.dart';
import 'package:plezy/services/storage_service.dart';
import 'package:plezy/theme/mono_theme.dart';
import 'package:provider/provider.dart';

import '../../test_helpers/backend_client_fixtures.dart';
import '../../test_helpers/multi_server_fixtures.dart';
import '../../test_helpers/prefs.dart';

// Every request the fake server saw, in order.
final _seen = <http.Request>[];

http.Response _json(Object? body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

Map<String, Object?> _authResponse(String name) => {
  'AccessToken': 'opaque-token',
  'User': {
    'Id': 'user-$name',
    'Name': name,
    'Policy': {'IsAdministrator': false},
  },
};

/// A MediaBrowser server with configurable public user list. Every request is
/// recorded so a test can assert what was *sent*, not only what was shown.
JellyfinConnectionAuthService _server({
  required Object? Function() publicUsers,
  String productName = 'Jellyfin Server',
  bool quickConnect = false,
  String serverName = 'Home',
}) {
  return JellyfinConnectionAuthService(
    clientName: 'Mujian',
    clientVersion: 'test',
    deviceName: 'TestDevice',
    testHttpClientFactory: () => MockClient((request) async {
      _seen.add(request);
      switch (request.url.path) {
        case '/System/Info/Public':
          return _json({'Id': 'srv-1', 'ServerName': serverName, 'Version': '10.9.0', 'ProductName': productName});
        case '/Users/Public':
          final users = publicUsers();
          return users is http.Response ? users : _json(users);
        case '/QuickConnect/Enabled':
          return _json(quickConnect);
        case '/QuickConnect/Initiate':
          return _json({'Code': '123456', 'Secret': 'qc-secret'});
        case '/QuickConnect/Connect':
          return _json({'Authenticated': true});
        case '/Users/AuthenticateByName':
        case '/Users/AuthenticateWithQuickConnect':
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          return _json(_authResponse(body['Username'] as String));
      }
      return http.Response('', 404);
    }),
  );
}

JellyfinConnectionAuthService _unreachable() => JellyfinConnectionAuthService(
  clientName: 'Mujian',
  clientVersion: 'test',
  deviceName: 'TestDevice',
  testHttpClientFactory: () => MockClient((_) async => http.Response('offline', 502)),
);

/// What `/Users/Public` returns: one account that needs no password and one
/// that does.
List<Map<String, Object?>> _people() => [
  {'Id': 'u1', 'Name': 'Alice', 'HasPassword': false},
  {'Id': 'u2', 'Name': 'Bob', 'HasPassword': true},
];

class _NoTimerPlexHomeService extends PlexHomeService {
  _NoTimerPlexHomeService({required super.connections, required super.profileConnections, required super.storage});

  @override
  Future<void> start() async {}

  @override
  Future<void> reloadFromStorage() async {}
}

class _QuietActiveProfileProvider extends ActiveProfileProvider {
  _QuietActiveProfileProvider({
    required super.registry,
    required super.plexHome,
    required super.connections,
    required super.profileConnections,
    required super.storage,
  });

  @override
  Future<void> initialize() async {}
}

class _CountingBinder extends ActiveProfileBinder {
  _CountingBinder({
    required super.activeProfile,
    required super.connections,
    required super.profileConnections,
    required super.serverManager,
    required super.multiServerProvider,
    required super.pinPrompt,
  });

  int calls = 0;

  @override
  Future<void> rebindIfActive(String profileId) async {
    calls++;
  }
}

/// Real registries on an in-memory database, so a sign-in is followed all the
/// way to what it commits.
class _Harness {
  _Harness._(
    this.db,
    this.storage,
    this.profiles,
    this.connections,
    this.profileConnections,
    this.activeProfiles,
    this.binder,
    this.multiServerProvider,
    this.plexHome,
  );

  final AppDatabase db;
  final StorageService storage;
  final ProfileRegistry profiles;
  final ConnectionRegistry connections;
  final ProfileConnectionRegistry profileConnections;
  final ActiveProfileProvider activeProfiles;
  final _CountingBinder binder;
  final MultiServerProvider multiServerProvider;
  final PlexHomeService plexHome;

  static Future<_Harness> create() async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final storage = await StorageService.getInstance();
    final profiles = ProfileRegistry(db);
    final connections = ConnectionRegistry(db);
    final profileConnections = ProfileConnectionRegistry(db);
    final plexHome = _NoTimerPlexHomeService(
      connections: connections,
      profileConnections: profileConnections,
      storage: storage,
    );
    final activeProfiles = _QuietActiveProfileProvider(
      registry: profiles,
      plexHome: plexHome,
      connections: connections,
      profileConnections: profileConnections,
      storage: storage,
    );
    final manager = MultiServerManager();
    final multiServerProvider = testMultiServerProvider(manager);
    final binder = _CountingBinder(
      activeProfile: activeProfiles,
      connections: connections,
      profileConnections: profileConnections,
      serverManager: manager,
      multiServerProvider: multiServerProvider,
      pinPrompt: (_, {String? errorMessage}) async => null,
    );
    return _Harness._(
      db,
      storage,
      profiles,
      connections,
      profileConnections,
      activeProfiles,
      binder,
      multiServerProvider,
      plexHome,
    );
  }

  Widget app(Widget home) {
    return MultiProvider(
      providers: [
        Provider<AppDatabase>.value(value: db),
        Provider<StorageService>.value(value: storage),
        Provider<ProfileRegistry>.value(value: profiles),
        Provider<ConnectionRegistry>.value(value: connections),
        Provider<ProfileConnectionRegistry>.value(value: profileConnections),
        ChangeNotifierProvider<ActiveProfileProvider>.value(value: activeProfiles),
        Provider<ActiveProfileBinder>.value(value: binder),
      ],
      child: MaterialApp(theme: monoTheme(MonoPalette.dark), home: home),
    );
  }

  Future<void> dispose() async {
    binder.dispose();
    multiServerProvider.dispose();
    await activeProfiles.resetForTesting();
    activeProfiles.dispose();
    await plexHome.dispose();
    await db.close();
  }
}

/// Settles animations with a ceiling, so a widget that never stops animating
/// fails this test in seconds instead of blocking the whole run.
Future<void> _settleFrames(WidgetTester tester) => tester.pumpAndSettle(
  const Duration(milliseconds: 100),
  EnginePhase.sendSemanticsUpdate,
  const Duration(seconds: 8),
);

/// Pumps past the in-memory database writes without waiting on real time.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  // Real work (the vault's key, the in-memory database) only advances when
  // the event loop gets control; a few real ticks let it land.
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(resetSharedPreferencesForTest);
  // Same reset the add-server form tests perform: the vault caches its key per
  // test, and a key minted in an earlier test's zone never resolves again.
  setUp(CredentialVault.resetKeyForTesting);
  setUp(_seen.clear);

  group('listPublicUsers', () {
    test('reads the id, name, password flag and picture tag of every user', () async {
      final service = _server(
        publicUsers: () => [
          {'Id': 'u1', 'Name': 'Alice', 'HasPassword': false, 'PrimaryImageTag': 'tag-a'},
          {'Id': 'u2', 'Name': 'Bob', 'HasPassword': true},
        ],
      );

      final users = await service.listPublicUsers('https://media.invalid');

      expect(users, [
        const PublicServerUser(id: 'u1', name: 'Alice', hasPassword: false, primaryImageTag: 'tag-a'),
        const PublicServerUser(id: 'u2', name: 'Bob', hasPassword: true),
      ]);
    });

    test('drops disabled accounts and skips rows that do not parse', () async {
      final service = _server(
        publicUsers: () => [
          {
            'Id': 'u1',
            'Name': 'Disabled',
            'Policy': {'IsDisabled': true},
          },
          'not a user',
          {'Id': '', 'Name': 'No id'},
          {'Id': 'u3', 'Name': 'Carol'},
        ],
      );

      final users = await service.listPublicUsers('https://media.invalid');

      expect(users!.single.name, 'Carol');
      expect(users.single.hasPassword, isFalse);
    });

    test('answers null, not an empty list, when the server could not be asked', () async {
      final refused = _server(publicUsers: () => http.Response('', 401));
      final offline = _unreachable();

      expect(await refused.listPublicUsers('https://media.invalid'), isNull);
      expect(await offline.listPublicUsers('https://media.invalid'), isNull);
    });
  });

  group('AuthScreen', () {
    testWidgets('lists what the network announced, each naming its own product', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: monoTheme(MonoPalette.dark),
          home: AuthScreen(
            discoveryFactory: () async => [
              DiscoveredJellyfinServer(
                address: 'http://192.168.5.4:5678',
                id: 'e1',
                name: 'Xiaoya',
                dialect: MediaBrowserDialect.emby,
              ),
              DiscoveredJellyfinServer(
                address: 'http://192.168.5.4:8096',
                id: 'j1',
                name: 'Home NAS',
                dialect: MediaBrowserDialect.jellyfin,
              ),
            ],
            authServiceFactory: (_) => _unreachable(),
          ),
        ),
      );
      await _settleFrames(tester);

      expect(find.text('Xiaoya'), findsOneWidget);
      expect(find.text('Emby · 192.168.5.4'), findsOneWidget);
      expect(find.text('Home NAS'), findsOneWidget);
      expect(find.text('Jellyfin · 192.168.5.4'), findsOneWidget);
      // The product is no longer a decision the user makes up front.
      expect(find.text('Jellyfin'), findsNothing);
      expect(find.text('Emby'), findsNothing);
      expect(find.text(t.auth.foundOnLan), findsOneWidget);
    });

    testWidgets('a silent network leaves no trace and no spinner', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: monoTheme(MonoPalette.dark),
          home: AuthScreen(discoveryFactory: () async => [], authServiceFactory: (_) => _unreachable()),
        ),
      );
      await _settleFrames(tester);

      expect(find.text(t.auth.searchingLan), findsNothing);
      expect(find.text(t.auth.foundOnLan), findsNothing);
      expect(find.text(t.auth.enterAddress), findsOneWidget);
      expect(find.text(t.auth.pairTitle), findsOneWidget);
    });

    testWidgets('saved servers are one row per place, and never repeated under found', (tester) async {
      final harness = await _Harness.create();
      await harness.connections.upsert(testJellyfinConnection(userId: 'a', userName: 'Alice'));
      await harness.connections.upsert(
        testJellyfinConnection(userId: 'b', userName: 'Bob', baseUrl: 'https://jf.example.com'),
      );
      await tester.pumpWidget(
        harness.app(
          AuthScreen(
            discoveryFactory: () async => [
              DiscoveredJellyfinServer(
                address: 'https://jf.example.com',
                id: 'srv-1',
                name: 'Home',
                dialect: MediaBrowserDialect.jellyfin,
              ),
            ],
            authServiceFactory: (_) => _unreachable(),
          ),
        ),
      );
      await _settleFrames(tester);

      expect(find.text(t.auth.savedServers), findsOneWidget);
      expect(find.text('Home'), findsOneWidget);
      expect(find.text('Jellyfin · jf.example.com · 2 account(s)'), findsOneWidget);
      expect(find.text(t.auth.foundOnLan), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await harness.dispose();
    });

    testWidgets('a typed address opens the server that answered, whatever its product', (tester) async {
      final harness = await _Harness.create();
      await tester.pumpWidget(
        harness.app(
          AuthScreen(
            discoveryFactory: () async => [],
            authServiceFactory: (_) =>
                _server(publicUsers: () => _people(), productName: 'Emby Server', serverName: 'Living Room'),
          ),
        ),
      );
      await _settleFrames(tester);

      await tester.enterText(find.byType(TextField), 'media.invalid');
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await _settleFrames(tester);

      expect(find.byType(ServerSignInScreen), findsOneWidget);
      expect(find.text('Living Room'), findsOneWidget);
      // The product the server *reported* names the header, not a guess.
      expect(find.text('Emby 10.9.0'), findsOneWidget);
      expect(find.text(t.auth.whoIsWatching), findsOneWidget);
      expect(find.text('Alice'), findsOneWidget);
      expect(_seen.where((r) => r.url.path == '/System/Info/Public'), isNotEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
      await harness.dispose();
    });
  });

  group('ServerSignInScreen', () {
    Future<(_Harness, Future<bool?> Function())> open(
      WidgetTester tester,
      JellyfinConnectionAuthService Function() server,
    ) async {
      final harness = await _Harness.create();
      // The vault mints its key on first use, which needs real time; doing it
      // here keeps the sign-in itself inside the test's fake clock.
      await tester.runAsync(() => CredentialVault.protect('vault-warmup'));
      late Future<bool?> route;
      await tester.pumpWidget(
        harness.app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => route = Navigator.of(context).push<bool>(
                MaterialPageRoute<bool>(
                  builder: (_) =>
                      ServerSignInScreen(address: 'https://media.invalid', authServiceFactory: (_) => server()),
                ),
              ),
              child: const Text('Open route'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open route'));
      await _settleFrames(tester);
      return (harness, () => route);
    }

    testWidgets('tapping a picture signs in with the name alone and commits one bundle', (tester) async {
      final (harness, result) = await open(tester, () => _server(publicUsers: () => _people()));

      await tester.tap(find.text('Alice'));
      await _settle(tester);

      expect(find.text('Open route'), findsOneWidget);
      expect(await result(), isTrue);
      final sent = _seen.where((r) => r.url.path == '/Users/AuthenticateByName').toList();
      expect(sent, hasLength(1));
      final body = jsonDecode(sent.single.body) as Map<String, dynamic>;
      expect(body['Username'], 'Alice');
      expect(body['Pw'], '');

      await tester.pumpWidget(const SizedBox.shrink());
      await harness.dispose();
    });

    testWidgets('a password is asked only after picking an account that has one', (tester) async {
      final (harness, _) = await open(tester, () => _server(publicUsers: () => _people()));

      expect(find.text(t.auth.passwordFor(user: 'Bob')), findsNothing);
      await tester.tap(find.text('Bob'));
      await _settleFrames(tester);

      expect(find.text(t.auth.passwordFor(user: 'Bob')), findsOneWidget);
      expect(_seen.where((r) => r.url.path == '/Users/AuthenticateByName'), isEmpty);

      await tester.enterText(find.byKey(const ValueKey('server-sign-in-password-field')), 'bob-password');
      await tester.tap(find.byKey(const ValueKey('server-sign-in-password-submit')));
      await _settle(tester);

      final sent = _seen.where((r) => r.url.path == '/Users/AuthenticateByName').toList();
      final body = jsonDecode(sent.single.body) as Map<String, dynamic>;
      expect(body['Username'], 'Bob');
      expect(body['Pw'], 'bob-password');

      await tester.pumpWidget(const SizedBox.shrink());
      await harness.dispose();
    });

    testWidgets('someone else opens a typed form without asking for a picture first', (tester) async {
      final (harness, _) = await open(tester, () => _server(publicUsers: () => _people()));

      await tester.tap(find.text(t.auth.otherUser));
      await _settleFrames(tester);

      expect(find.byKey(const ValueKey('server-sign-in-username')), findsOneWidget);
      expect(find.text(t.auth.backToUsers), findsOneWidget);

      await tester.tap(find.text(t.auth.backToUsers));
      await _settleFrames(tester);
      expect(find.text('Alice'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await harness.dispose();
    });

    testWidgets('a list that could not be read says so and still signs in', (tester) async {
      final (harness, result) = await open(tester, () => _server(publicUsers: () => http.Response('nope', 500)));
      await _settleFrames(tester);

      expect(find.text(t.auth.usersUnavailable), findsOneWidget);
      expect(find.byKey(const ValueKey('server-sign-in-username')), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('server-sign-in-username')), 'Hidden');
      await tester.enterText(find.byKey(const ValueKey('server-sign-in-password-field')), 'pw');
      await tester.tap(find.byKey(const ValueKey('server-sign-in-submit')));
      await _settle(tester);

      expect(await result(), isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await harness.dispose();
    });

    testWidgets('choosing another server leaves without signing anyone in', (tester) async {
      final (harness, result) = await open(tester, () => _server(publicUsers: () => _people()));

      await tester.tap(find.text(t.auth.changeServer));
      await _settleFrames(tester);

      expect(await result(), isNull);
      expect(_seen.where((r) => r.url.path == '/Users/AuthenticateByName'), isEmpty);
      expect(harness.binder.calls, 0);

      await tester.pumpWidget(const SizedBox.shrink());
      await harness.dispose();
    });
  });
}
