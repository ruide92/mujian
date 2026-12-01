import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_browser_dialect.dart';
import 'package:plezy/services/pairing/pairing_server.dart';

/// Exercises the whole LAN pairing contract over a real socket: the page the
/// phone opens, the six-digit fallback, the token check, the submission event
/// and the outcome the phone polls for.
void main() {
  Uri endpoint(PairingSession session, String pathAndQuery) {
    final port = session.lanAddress.split(':').last;
    return Uri.parse('http://127.0.0.1:$port$pathAndQuery');
  }

  String tokenOf(PairingSession session) => Uri.parse(session.pairUrl).queryParameters['t']!;

  Future<_Res> send(String method, Uri uri, {Map<String, String>? form}) async {
    final client = HttpClient();
    try {
      final request = await client.openUrl(method, uri);
      request.followRedirects = false;
      if (form != null) {
        final body = form.entries
            .map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
            .join('&');
        request.headers.contentType = ContentType('application', 'x-www-form-urlencoded', charset: 'utf-8');
        request.write(body);
      }
      final response = await request.close();
      final text = await response.transform(utf8.decoder).join();
      return _Res(response.statusCode, text, response.headers.value(HttpHeaders.locationHeader));
    } finally {
      client.close(force: true);
    }
  }

  test('serves the pairing pages, gates on the token and reports the outcome', () async {
    final session = await PairingServer.start(ttl: const Duration(minutes: 2));
    addTearDown(session.close);
    final token = tokenOf(session);

    expect(token.length, 32, reason: 'token is 128 bits of hex');
    expect(session.code.length, 6);
    expect(session.pairUrl, contains(':${session.lanAddress.split(':').last}/pair?t=$token'));

    // Bare address → code entry page (the fallback when the QR won't scan).
    final codePage = await send('GET', endpoint(session, '/'));
    expect(codePage.status, 200);
    expect(codePage.body, contains('配对码'));

    // Wrong code is rejected and counted, not accepted.
    final badCode = await send('POST', endpoint(session, '/code'), form: {'code': '000000'});
    expect(badCode.status, 401);

    // Right code hands off to the token-bearing URL.
    final goodCode = await send('POST', endpoint(session, '/code'), form: {'code': session.code});
    expect(goodCode.status, 302);
    expect(goodCode.location, '/pair?t=$token');

    // The secret is the only way in.
    expect((await send('GET', endpoint(session, '/pair?t=deadbeef'))).status, 403);
    final form = await send('GET', endpoint(session, '/pair?t=$token'));
    expect(form.status, 200);
    expect(form.body, contains('服务器地址'));
    expect(form.body, contains('Jellyfin'));

    // A submit surfaces on the stream with the typed values.
    final submissions = <PairingSubmission>[];
    final sub = session.submissions.listen(submissions.add);
    addTearDown(sub.cancel);

    final submitted = await send(
      'POST',
      endpoint(session, '/pair?t=$token'),
      form: {'kind': 'emby', 'url': ' http://192.168.5.4:8096 ', 'user': 'rider', 'pass': 'p@ss word'},
    );
    expect(submitted.status, 200);

    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(submissions, hasLength(1));
    expect(submissions.single.dialect, MediaBrowserDialect.emby);
    expect(submissions.single.baseUrl, 'http://192.168.5.4:8096');
    expect(submissions.single.username, 'rider');
    expect(submissions.single.password, 'p@ss word');

    // Phone polls: still working.
    expect((await send('GET', endpoint(session, '/result?t=$token'))).body, contains('waiting'));

    // Desktop reports a failure → phone can see it and try again.
    session.reportOutcome(const PairingOutcome.failure('密码不正确'));
    final failed = jsonDecode((await send('GET', endpoint(session, '/result?t=$token'))).body) as Map;
    expect(failed['state'], 'error');
    expect(failed['message'], '密码不正确');

    // A retry clears the previous outcome.
    await send('POST', endpoint(session, '/pair?t=$token'), form: {'kind': 'jellyfin', 'url': 'h', 'user': 'u'});
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(submissions, hasLength(2));
    expect(submissions.last.dialect, MediaBrowserDialect.jellyfin);
    expect((await send('GET', endpoint(session, '/result?t=$token'))).body, contains('waiting'));

    // Desktop reports success → phone shows the checkmark.
    session.reportOutcome(const PairingOutcome.success());
    expect((await send('GET', endpoint(session, '/result?t=$token'))).body, contains('ok'));
  });

  test('incomplete submissions are refused instead of authenticating with blanks', () async {
    final session = await PairingServer.start(ttl: const Duration(minutes: 2));
    addTearDown(session.close);
    final token = tokenOf(session);
    final submissions = <PairingSubmission>[];
    final sub = session.submissions.listen(submissions.add);
    addTearDown(sub.cancel);

    final response = await send(
      'POST',
      endpoint(session, '/pair?t=$token'),
      form: {'kind': 'emby', 'url': ' ', 'user': ''},
    );
    expect(response.status, 400);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(submissions, isEmpty);
  });

  test('a closed session stops serving', () async {
    final session = await PairingServer.start(ttl: const Duration(minutes: 2));
    final token = tokenOf(session);
    final url = endpoint(session, '/pair?t=$token');
    await session.close();

    await expectLater(send('GET', url), throwsA(isA<SocketException>()));
  });
}

class _Res {
  const _Res(this.status, this.body, this.location);

  final int status;
  final String body;
  final String? location;
}
