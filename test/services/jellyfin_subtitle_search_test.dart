import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:plezy/database/app_database.dart';
import 'package:plezy/media/subtitle_search_result.dart';
import 'package:plezy/services/jellyfin_api_cache.dart';

import '../test_helpers/backend_client_fixtures.dart';
import '../test_helpers/http_fixtures.dart';

/// One `RemoteSubtitleInfo` row as Jellyfin 10.11 serialises it.
Map<String, dynamic> _remoteRow({
  String id = 'sub-1',
  String name = 'The.Matrix.1999.1080p.BluRay.srt',
  String provider = 'Open Subtitles',
  String format = 'srt',
  String language = 'chi',
  double? communityRating = 6.5,
  int downloadCount = 12400,
  bool hashMatch = false,
  bool forced = false,
  bool hearingImpaired = false,
}) => {
  'Id': id,
  'Name': name,
  'ProviderName': provider,
  'Format': format,
  'Language': language,
  'CommunityRating': ?communityRating,
  'DownloadCount': downloadCount,
  'IsHashMatch': hashMatch,
  'Forced': forced,
  'HearingImpaired': hearingImpaired,
};

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    JellyfinApiCache.initialize(db);
  });

  tearDown(() async {
    await db.close();
  });

  test('asks the provider route with the ISO 639-2/B code and maps every row', () async {
    late Uri requested;
    final client = testJellyfinClient(
      handler: (request) async {
        requested = request.url;
        return jsonResponse([
          _remoteRow(),
          _remoteRow(id: 'sub-2', name: 'Matrix.CHT.ass', format: 'ass', hashMatch: true, communityRating: 9),
        ]);
      },
    );
    addTearDown(client.close);

    final results = await client.searchExternalSubtitles('item-1', language: 'zh');

    // The UI speaks 639-1; the route is keyed on 639-2 and prefers the
    // bibliographic spelling OpenSubtitles uses.
    expect(requested.path, '/Items/item-1/RemoteSearch/Subtitles/chi');
    expect(results, hasLength(2));

    final first = results.first;
    expect(first.id, 'sub-1');
    expect(first.title, 'The.Matrix.1999.1080p.BluRay.srt');
    expect(first.description, 'Open Subtitles · srt · 12.4k↓');
    // Reported 639-2 comes back as 639-1 so the sheet's language state and the
    // result agree regardless of which form the server used.
    expect(first.language, 'zh');
    expect(first.format, 'srt');
    expect(first.score, 65);
    expect(first.perfectMatch, isFalse);

    expect(results.last.perfectMatch, isTrue);
    expect(results.last.score, 90);
    expect(results.last.format, 'ass');
  });

  test('passes an unrecognised language through instead of dropping it', () async {
    late Uri requested;
    final client = testJellyfinClient(
      handler: (request) async {
        requested = request.url;
        return jsonResponse(<Object>[]);
      },
    );
    addTearDown(client.close);

    final results = await client.searchExternalSubtitles('item-1', language: 'xx');

    expect(requested.path, '/Items/item-1/RemoteSearch/Subtitles/xx');
    expect(results, isEmpty, reason: 'a server with no provider plugin answers with an empty list');
  });

  test('drops rows the download route could not address', () async {
    final client = testJellyfinClient(
      handler: (_) async => jsonResponse([
        {'Name': 'no id, unusable'},
        _remoteRow(),
      ]),
    );
    addTearDown(client.close);

    final results = await client.searchExternalSubtitles('item-1', language: 'en');

    expect(results.map((r) => r.id), ['sub-1']);
  });

  test('reports no score when the provider does not volunteer one', () async {
    final client = testJellyfinClient(
      handler: (_) async => jsonResponse([_remoteRow(communityRating: null, downloadCount: 0)]),
    );
    addTearDown(client.close);

    final result = (await client.searchExternalSubtitles('item-1', language: 'zh')).single;

    expect(result.score, isNull);
    expect(result.description, 'Open Subtitles · srt', reason: 'no popularity suffix at zero downloads');
  });

  test('downloads by provider id and invalidates the cached item', () async {
    final requests = <String>[];
    final client = testJellyfinClient(
      handler: (request) async {
        requests.add('${request.method} ${request.url.path}');
        if (request.method == 'POST') return http.Response('', 204);
        return jsonResponse(<Object>[]);
      },
    );
    addTearDown(client.close);

    const result = SubtitleSearchResult(id: 'sub-9', title: 'track', language: 'zh', format: 'srt');

    expect(await client.downloadExternalSubtitle('item-1', result), isTrue);
    expect(requests, ['POST /Items/item-1/RemoteSearch/Subtitles/sub-9']);
  });

  test('surfaces an auth rejection from the provider route', () async {
    final client = testJellyfinClient(
      handler: (_) async => jsonResponse({'error': 'denied'}, status: 401),
    );
    addTearDown(client.close);

    await expectLater(client.searchExternalSubtitles('item-1', language: 'zh'), throwsA(isA<Exception>()));
  });

  test('uses the same routes on the Emby dialect', () async {
    late Uri requested;
    final client = testEmbyClient(
      handler: (request) async {
        requested = request.url;
        return jsonResponse([_remoteRow()]);
      },
    );
    addTearDown(client.close);

    final results = await client.searchExternalSubtitles('item-1', language: 'zh');

    expect(requested.path, '/Items/item-1/RemoteSearch/Subtitles/chi');
    expect(results, hasLength(1));
  });

  test('goes quiet in offline mode instead of hitting the network', () async {
    final client = testJellyfinClient(handler: (_) async => fail('offline mode must not issue a request'));
    addTearDown(client.close);
    client.setOfflineMode(true);

    expect(await client.searchExternalSubtitles('item-1', language: 'zh'), isEmpty);
  });
}
