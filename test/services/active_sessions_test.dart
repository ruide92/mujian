import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/database/app_database.dart';
import 'package:plezy/media/active_session.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/services/plex_api_cache.dart';
import 'package:plezy/services/jellyfin_client.dart';

import '../test_helpers/backend_client_fixtures.dart';
import '../test_helpers/http_fixtures.dart';

/// Plex `/status/sessions` puts the playing item at the container root with the
/// who/what/where spread across `User`, `Player`, `Session` and an optional
/// `TranscodeSession`.
Map<String, dynamic> _plexVideo({
  String type = 'episode',
  String title = 'Pilot',
  String? grandparentTitle = 'The Show',
  String? parentTitle = 'Season 1',
  int viewOffset = 600000,
  int duration = 2700000,
  bool transcoding = false,
  bool paused = false,
  String location = 'lan',
  String? videoResolution = '1080',
}) => {
  'type': type,
  'title': title,
  'grandparentTitle': ?grandparentTitle,
  'parentTitle': ?parentTitle,
  'ratingKey': '101',
  'thumb': '/library/metadata/101/thumb/1700000000',
  'viewOffset': '$viewOffset',
  'duration': '$duration',
  'User': {'id': '1', 'title': 'xiaoya'},
  'Player': {'title': 'MacBook Pro', 'product': 'Plex for macOS', 'state': paused ? 'paused' : 'playing'},
  'Session': {'id': 'session-abc', 'location': location},
  if (transcoding) 'TranscodeSession': {'key': '/transcode/sessions/xyz', 'progress': 0.4},
  if (videoResolution != null)
    'Media': [
      {'videoResolution': videoResolution, 'videoCodec': 'h264'},
    ],
};

/// `SessionInfo` as Jellyfin 10.11 serialises it. `nowPlaying` null means the
/// client is connected but idle.
Map<String, dynamic> _jellyfinSession({
  String id = 'sess-1',
  String? userName = 'xiaoya',
  String deviceName = 'Living Room TV',
  String client = 'Findroid',
  Map<String, dynamic>? nowPlaying,
  int positionTicks = 6000000000,
  bool paused = false,
  String playMethod = 'DirectPlay',
  Map<String, dynamic>? transcoding,
}) => {
  'Id': id,
  'UserName': ?userName,
  'DeviceName': deviceName,
  'Client': client,
  'LastActivityDate': '2026-12-01T11:30:00.0000000Z',
  'PlayState': {'PositionTicks': positionTicks, 'IsPaused': paused},
  'PlayMethod': playMethod,
  'NowPlayingItem': ?nowPlaying,
  'TranscodingInfo': ?transcoding,
};

Map<String, dynamic> _jellyfinEpisode({int? runTimeTicks = 27000000000, int? streamHeight = 1080}) => {
  'Id': 'item-9',
  'Name': 'Pilot',
  'Type': 'Episode',
  'SeriesName': 'The Show',
  'SeasonName': 'Season 1',
  'RunTimeTicks': ?runTimeTicks,
  'ParentThumbItemId': 'series-1',
  'ParentThumbImageTag': 'tag-series',
  'MediaSources': [
    {
      'RunTimeTicks': runTimeTicks,
      'MediaStreams': [
        {'Type': 'Audio', 'Height': 0},
        if (streamHeight != null) {'Type': 'Video', 'Height': streamHeight},
      ],
    },
  ],
};

void main() {
  // Both clients resolve their cache through a singleton, so the Plex group
  // needs a database before any client is constructed.
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    PlexApiCache.initialize(db);
  });

  tearDown(() async {
    await db.close();
  });

  group('Plex sessions', () {
    test('maps a playing episode out of the nested objects', () async {
      final client = testPlexClient(
        handler: (request) async {
          expect(request.url.path, '/status/sessions');
          return jsonResponse({
            'MediaContainer': {
              'size': 1,
              'Video': [_plexVideo()],
            },
          });
        },
      );
      addTearDown(client.close);

      final session = (await client.fetchActiveSessions()).single;

      expect(session.id, 'session-abc');
      expect(session.userName, 'xiaoya');
      expect(session.deviceName, 'MacBook Pro');
      expect(session.clientName, 'Plex for macOS');
      expect(session.title, 'Pilot');
      expect(session.subtitle, 'The Show · Season 1');
      expect(session.itemId, '101');
      expect(session.artworkPath, '/library/metadata/101/thumb/1700000000');
      expect(session.position, const Duration(minutes: 10));
      expect(session.duration, const Duration(minutes: 45));
      expect(session.isPaused, isFalse);
      expect(session.playMethod, SessionPlayMethod.direct);
      expect(session.videoLabel, '1080p');
      expect(session.isLocal, isTrue);
      expect(session.progress, closeTo(10 / 45, 1e-9));
      expect(session.remaining, const Duration(minutes: 35));
    });

    test('reads a TranscodeSession as transcoding and keeps the pause state', () async {
      final client = testPlexClient(
        handler: (_) async => jsonResponse({
          'MediaContainer': {
            'size': 1,
            'Video': [_plexVideo(transcoding: true, paused: true, location: 'wan')],
          },
        }),
      );
      addTearDown(client.close);

      final session = (await client.fetchActiveSessions()).single;

      expect(session.playMethod, SessionPlayMethod.transcode);
      expect(session.isPaused, isTrue);
      expect(session.isLocal, isFalse, reason: 'a remote stream is not a LAN session');
    });

    test('includes music sessions and tolerates a missing resolution', () async {
      final client = testPlexClient(
        handler: (_) async => jsonResponse({
          'MediaContainer': {
            'size': 1,
            'Track': [
              _plexVideo(
                type: 'track',
                title: 'Track 4',
                grandparentTitle: 'The Album',
                parentTitle: null,
                videoResolution: null,
              ),
            ],
          },
        }),
      );
      addTearDown(client.close);

      final session = (await client.fetchActiveSessions()).single;

      expect(session.title, 'Track 4');
      expect(session.videoLabel, isNull);
      expect(session.subtitle, 'The Album', reason: 'a track has an album but no season');
    });

    test('an empty container is an empty house, not an error', () async {
      final client = testPlexClient(
        handler: (_) async => jsonResponse({
          'MediaContainer': {'size': 0},
        }),
      );
      addTearDown(client.close);

      expect(await client.fetchActiveSessions(), isEmpty);
    });

    test('reports no progress when the server did not send a duration', () async {
      final client = testPlexClient(
        handler: (_) async => jsonResponse({
          'MediaContainer': {
            'size': 1,
            'Video': [_plexVideo(duration: 0)],
          },
        }),
      );
      addTearDown(client.close);

      final session = (await client.fetchActiveSessions()).single;

      expect(session.progress, isNull);
      expect(session.remaining, isNull);
    });
  });

  group('Jellyfin sessions', () {
    test('drops idle clients so an open app is not a playing session', () async {
      final client = testJellyfinClient(
        handler: (request) async {
          expect(request.url.path, '/Sessions');
          return jsonResponse([
            _jellyfinSession(id: 'idle-1', nowPlaying: null),
            _jellyfinSession(nowPlaying: _jellyfinEpisode()),
          ]);
        },
      );
      addTearDown(client.close);

      final sessions = await client.fetchActiveSessions();

      expect(sessions, hasLength(1));
      expect(sessions.single.id, 'sess-1');
    });

    test('maps ticks, series context, and the parent thumb', () async {
      final client = testJellyfinClient(
        handler: (_) async => jsonResponse([_jellyfinSession(nowPlaying: _jellyfinEpisode())]),
      );
      addTearDown(client.close);

      final session = (await client.fetchActiveSessions()).single;

      expect(session.userName, 'xiaoya');
      expect(session.deviceName, 'Living Room TV');
      expect(session.clientName, 'Findroid');
      expect(session.title, 'Pilot');
      expect(session.subtitle, 'The Show · Season 1');
      expect(session.position, const Duration(minutes: 10));
      expect(session.duration, const Duration(minutes: 45));
      expect(session.playMethod, SessionPlayMethod.direct);
      expect(session.videoLabel, '1080p');
      // An episode has no primary image of its own here, so the series thumb is
      // what the row paints.
      expect(session.artworkPath, '/Items/series-1/Images/Thumb?tag=tag-series');
    });

    test('DirectStream is not transcoding', () async {
      final client = testJellyfinClient(
        handler: (_) async =>
            jsonResponse([_jellyfinSession(playMethod: 'DirectStream', nowPlaying: _jellyfinEpisode())]),
      );
      addTearDown(client.close);

      expect((await client.fetchActiveSessions()).single.playMethod, SessionPlayMethod.direct);
    });

    test('prefers the transcode target resolution while transcoding', () async {
      final client = testJellyfinClient(
        handler: (_) async => jsonResponse([
          _jellyfinSession(
            playMethod: 'Transcode',
            paused: true,
            nowPlaying: _jellyfinEpisode(streamHeight: 2160),
            transcoding: {'Height': 720},
          ),
        ]),
      );
      addTearDown(client.close);

      final session = (await client.fetchActiveSessions()).single;

      expect(session.playMethod, SessionPlayMethod.transcode);
      expect(session.videoLabel, '720p', reason: 'the viewer sees the stream they are actually getting');
      expect(session.isPaused, isTrue);
    });

    test('a non-admin account sees only its own sessions instead of an error', () async {
      // Jellyfin answers 403 for the server-wide list when the token is not an
      // administrator. That is not something the user can fix from here.
      final client = testJellyfinClient(handler: (_) async => jsonResponse({'error': 'forbidden'}, status: 403));
      addTearDown(client.close);

      expect(await client.fetchActiveSessions(), isEmpty);
    });

    test('an auth rejection still propagates', () async {
      final client = testJellyfinClient(handler: (_) async => jsonResponse({'error': 'no'}, status: 401));
      addTearDown(client.close);

      await expectLater(client.fetchActiveSessions(), throwsA(isA<Exception>()));
    });

    test('goes quiet in offline mode', () async {
      final JellyfinClient client = testJellyfinClient(handler: (_) async => fail('offline must not call out'));
      addTearDown(client.close);
      client.setOfflineMode(true);

      expect(await client.fetchActiveSessions(), isEmpty);
    });
  });

  group('stopping a session', () {
    test('Jellyfin issues a playback stop command, not a session delete', () async {
      late String method;
      late String path;
      final client = testJellyfinClient(
        handler: (request) async {
          method = request.method;
          path = request.url.path;
          return jsonResponse({});
        },
      );
      addTearDown(client.close);

      // `DELETE /Sessions/{id}` would remove the session entry instead of
      // ending playback; the command route is the one that stops the stream.
      expect(await client.terminateSession('sess-1'), isTrue);
      expect(method, 'POST');
      expect(path, '/Sessions/sess-1/Playing/Stop');
    });

    test('a stream that already ended counts as stopped', () async {
      final client = testJellyfinClient(handler: (_) async => jsonResponse({'error': 'gone'}, status: 404));
      addTearDown(client.close);

      expect(await client.terminateSession('sess-1'), isTrue);
    });

    test('a refused stop is reported, not swallowed', () async {
      final client = testJellyfinClient(handler: (_) async => jsonResponse({'error': 'no'}, status: 500));
      addTearDown(client.close);

      await expectLater(client.terminateSession('sess-1'), throwsA(isA<Exception>()));
    });

    test('Plex terminates by the session id it reported', () async {
      late Uri url;
      final client = testPlexClient(
        handler: (request) async {
          url = request.url;
          return jsonResponse({
            'MediaContainer': {'size': 0},
          });
        },
      );
      addTearDown(client.close);

      expect(await client.terminateSession('session-abc'), isTrue);
      expect(url.path, '/status/sessions/terminate');
      expect(url.queryParameters['sessionId'], 'session-abc');
    });

    test('stop goes quiet in offline mode', () async {
      final JellyfinClient client = testJellyfinClient(handler: (_) async => fail('offline must not call out'));
      addTearDown(client.close);
      client.setOfflineMode(true);

      expect(await client.terminateSession('sess-1'), isFalse);
    });
  });

  group('session kinds', () {
    // The row needs the kind to open the item it is playing; an unmapped type
    // is deliberately left unknown so the row cannot open an empty page.
    test('Plex type maps to the neutral kind', () async {
      final client = testPlexClient(
        handler: (_) async => jsonResponse({
          'MediaContainer': {
            'size': 1,
            'Video': [_plexVideo(type: 'movie', parentTitle: null, grandparentTitle: null)],
          },
        }),
      );
      addTearDown(client.close);

      expect((await client.fetchActiveSessions()).single.kind, MediaKind.movie);
    });

    test('an unmodelled Plex type stays unknown', () async {
      final client = testPlexClient(
        handler: (_) async => jsonResponse({
          'MediaContainer': {
            'size': 1,
            'Video': [_plexVideo(type: 'photodirectory')],
          },
        }),
      );
      addTearDown(client.close);

      expect((await client.fetchActiveSessions()).single.kind, MediaKind.unknown);
    });

    test('Jellyfin BaseItemKind maps to the neutral kind', () async {
      final client = testJellyfinClient(
        handler: (_) async => jsonResponse([
          _jellyfinSession(nowPlaying: {'Id': 'ep-1', 'Name': 'Pilot', 'Type': 'Episode'}),
        ]),
      );
      addTearDown(client.close);

      expect((await client.fetchActiveSessions()).single.kind, MediaKind.episode);
    });
  });
}
