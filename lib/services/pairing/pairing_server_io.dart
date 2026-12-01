import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../../media/media_browser_dialect.dart';
import '../../utils/app_logger.dart';
import 'pairing_models.dart';

/// LAN pairing listener backing the "扫码登录" screen.
///
/// Binds an ephemeral port on `0.0.0.0`, serves a single self-contained form,
/// and turns each submit into a [PairingSubmission] event. No cloud service,
/// no account: the QR is a plain `http://<lan-ip>:<port>` URL, so any phone
/// camera can open it in the browser it already has.
///
/// Security posture (matching the threat model of a home LAN):
/// - the URL carries a 128-bit secret, the fallback page a 6-digit code capped
///   at [_maxCodeAttempts] tries;
/// - the session dies after [PairingSession.ttl] or on the first success;
/// - request bodies are capped so a stray client cannot buffer us out;
/// - responses are `no-store` so the credential form is never cached.
class PairingServer implements PairingSession {
  PairingServer._({
    required HttpServer listener,
    required this.code,
    required this.expiresAt,
    required this.ttl,
    required String secret,
    required String? lanIp,
  }) : _server = listener,
       _secret = secret,
       _lanIp = lanIp;

  static const int _maxBodyBytes = 16 * 1024;
  static const int _maxCodeAttempts = 5;

  final HttpServer _server;
  final String _secret;

  /// Null when no non-loopback IPv4 interface exists (airplane mode, web-only
  /// container). The screen still works over loopback for testing.
  final String? _lanIp;

  @override
  final String code;

  @override
  final DateTime expiresAt;

  @override
  final Duration ttl;

  final StreamController<PairingSubmission> _submissions = StreamController<PairingSubmission>.broadcast();
  StreamSubscription<HttpRequest>? _requests;
  Timer? _expiryTimer;
  PairingOutcome? _outcome;
  int _codeAttempts = 0;
  bool _closed = false;

  /// Starts the listener. Throws [PairingException] when no socket can be
  /// bound, which the screen surfaces as "当前平台不支持扫码登录" rather than
  /// leaving a blank QR behind.
  static Future<PairingSession> start({Duration ttl = const Duration(minutes: 5)}) async {
    final random = Random.secure();
    final secret = _randomHex(random, 16);
    final code = (100000 + random.nextInt(900000)).toString();

    HttpServer server;
    try {
      server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    } on SocketException catch (e) {
      throw PairingException('无法在局域网内启动配对服务：${e.message}');
    } on Object catch (e) {
      throw PairingException('无法在局域网内启动配对服务：$e');
    }

    final session = PairingServer._(
      listener: server,
      code: code,
      expiresAt: DateTime.now().add(ttl),
      ttl: ttl,
      secret: secret,
      lanIp: await _detectLanIp(),
    );
    session._listen();
    session._expiryTimer = Timer(ttl, session._onExpired);
    return session;
  }

  @override
  String get lanAddress => '${_lanIp ?? '127.0.0.1'}:${_server.port}';

  @override
  String get pairUrl => 'http://$lanAddress/pair?t=$_secret';

  /// Loopback form of [pairUrl]. Useful when the OS firewall blocks inbound
  /// LAN traffic: the same flow still completes in this machine's browser.
  String get loopbackPairUrl => 'http://127.0.0.1:${_server.port}/pair?t=$_secret';

  @override
  Stream<PairingSubmission> get submissions => _submissions.stream;

  @override
  void reportOutcome(PairingOutcome outcome) {
    if (_closed) return;
    _outcome = outcome;
    if (outcome.ok) {
      // Give the page a beat to render the checkmark before the socket dies.
      unawaited(Future<void>.delayed(const Duration(milliseconds: 1500), close));
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _expiryTimer?.cancel();
    await _requests?.cancel();
    try {
      await _server.close(force: true);
    } on Object {
      // Already closed by the peer.
    }
    await _submissions.close();
  }

  void _listen() {
    _requests = _server.listen(
      (request) => unawaited(_handle(request)),
      onError: (Object error) => appLogger.w('Pairing listener error', error: error),
    );
  }

  void _onExpired() {
    if (_closed) return;
    unawaited(close());
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      if (_closed) {
        await _html(response, _kGonePage, status: HttpStatus.gone);
        return;
      }
      if (DateTime.now().isAfter(expiresAt)) {
        await _html(response, _kGonePage, status: HttpStatus.gone);
        return;
      }

      final path = request.uri.path;
      if (request.method == 'GET' && (path == '/' || path == '/code')) {
        await _serveCodeEntry(response, request.uri.queryParameters['e']);
        return;
      }
      if (request.method == 'POST' && path == '/code') {
        await _handleCodeSubmit(request, response);
        return;
      }
      if (request.method == 'GET' && path == '/pair') {
        await _servePairForm(response, request);
        return;
      }
      if (request.method == 'POST' && path == '/pair') {
        await _handlePairSubmit(request, response);
        return;
      }
      if (request.method == 'GET' && path == '/result') {
        await _serveResult(response, request);
        return;
      }
      await _html(response, _kNotFoundPage, status: HttpStatus.notFound);
    } on Object catch (error) {
      appLogger.w('Pairing request failed', error: error);
      try {
        await _html(response, _kNotFoundPage, status: HttpStatus.internalServerError);
      } on Object {
        // Response already gone — nothing to report.
      }
    }
  }

  bool _tokenMatches(HttpRequest request) => request.uri.queryParameters['t'] == _secret;

  Future<void> _serveCodeEntry(HttpResponse response, String? error) async {
    await _html(response, _renderCodePage(error));
  }

  Future<void> _handleCodeSubmit(HttpRequest request, HttpResponse response) async {
    final form = await _readForm(request);
    if (_codeAttempts >= _maxCodeAttempts) {
      await _html(response, _renderCodePage(_kTooManyAttempts), status: HttpStatus.tooManyRequests);
      return;
    }
    final submitted = (form['code'] ?? '').trim();
    if (submitted != code) {
      _codeAttempts++;
      await _html(response, _renderCodePage(_kBadCode), status: HttpStatus.unauthorized);
      return;
    }
    response.statusCode = HttpStatus.found;
    response.headers.set(HttpHeaders.locationHeader, '/pair?t=$_secret');
    await response.close();
  }

  Future<void> _servePairForm(HttpResponse response, HttpRequest request) async {
    if (!_tokenMatches(request)) {
      await _html(response, _kNotFoundPage, status: HttpStatus.forbidden);
      return;
    }
    await _html(response, _renderPairPage(request.uri.queryParameters['e']));
  }

  Future<void> _handlePairSubmit(HttpRequest request, HttpResponse response) async {
    if (!_tokenMatches(request)) {
      await _html(response, _kNotFoundPage, status: HttpStatus.forbidden);
      return;
    }
    final form = await _readForm(request);
    final url = (form['url'] ?? '').trim();
    final username = (form['user'] ?? '').trim();
    final password = form['pass'] ?? '';
    if (url.isEmpty || username.isEmpty) {
      await _html(response, _renderPairPage(_kMissingFields), status: HttpStatus.badRequest);
      return;
    }

    _outcome = null;
    _submissions.add(
      PairingSubmission(
        dialect: form['kind'] == MediaBrowserDialect.jellyfin.id
            ? MediaBrowserDialect.jellyfin
            : MediaBrowserDialect.emby,
        baseUrl: url,
        username: username,
        password: password,
      ),
    );
    await _html(response, _kWaitingPage.replaceAll('{{T}}', _secret));
  }

  Future<void> _serveResult(HttpResponse response, HttpRequest request) async {
    if (!_tokenMatches(request)) {
      response.statusCode = HttpStatus.forbidden;
      await response.close();
      return;
    }
    final outcome = _outcome;
    final state = outcome == null
        ? 'waiting'
        : outcome.ok
        ? 'ok'
        : 'error';
    response.headers.contentType = ContentType('application', 'json', charset: 'utf-8');
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.write(jsonEncode({'state': state, 'message': outcome?.message}));
    await response.close();
  }

  Future<Map<String, String>> _readForm(HttpRequest request) async {
    if (request.contentLength > _maxBodyBytes) {
      throw const FormatException('Pairing request body too large');
    }
    final body = await utf8.decoder.bind(request).join();
    if (body.length > _maxBodyBytes) {
      throw const FormatException('Pairing request body too large');
    }
    return Uri.splitQueryString(body);
  }

  Future<void> _html(HttpResponse response, String body, {int status = HttpStatus.ok}) async {
    response.statusCode = status;
    response.headers.contentType = ContentType('text', 'html', charset: 'utf-8');
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.write(body);
    await response.close();
  }

  String _renderCodePage(String? error) => _kCodePage
      .replaceAll('{{ADDR}}', _escape(lanAddress))
      .replaceAll('{{ERR}}', error == null ? '' : '<p class="err">${_escape(error)}</p>');

  String _renderPairPage(String? error) => _kPairPage
      .replaceAll('{{T}}', _secret)
      .replaceAll('{{MIN}}', _minutesLeft().toString())
      .replaceAll('{{ERR}}', error == null ? '' : '<p class="err">${_escape(error)}</p>');

  int _minutesLeft() {
    final left = expiresAt.difference(DateTime.now()).inMinutes;
    return left < 1 ? 1 : left;
  }

  static String _randomHex(Random random, int bytes) {
    final buffer = StringBuffer();
    for (var i = 0; i < bytes; i++) {
      buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  /// Picks the address a phone on the same Wi-Fi should use. Ranked rather
  /// than "first non-loopback" because a machine with Docker, VPN or Tailscale
  /// exposes several candidates and the wrong one simply times out when
  /// scanned.
  static Future<String?> _detectLanIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
        includeLinkLocal: false,
      );
      final candidates = <String>[
        for (final interface in interfaces)
          for (final address in interface.addresses) address.address,
      ];
      if (candidates.isEmpty) return null;
      candidates.sort((a, b) => _addressRank(a).compareTo(_addressRank(b)));
      return candidates.first;
    } on Object catch (error) {
      appLogger.w('Pairing LAN address detection failed', error: error);
      return null;
    }
  }

  static int _addressRank(String address) {
    if (address.startsWith('192.168.')) return 0;
    if (address.startsWith('10.')) return 1;
    final cgnat = RegExp(r'^100\.(\d+)\.').firstMatch(address);
    if (cgnat != null) {
      final second = int.tryParse(cgnat.group(1)!) ?? 0;
      if (second >= 64 && second <= 127) return 4; // Tailscale / CGNAT
    }
    final private = RegExp(r'^172\.(\d+)\.').firstMatch(address);
    if (private != null) {
      final second = int.tryParse(private.group(1)!) ?? 0;
      if (second >= 16 && second <= 31) return 2;
    }
    return 3;
  }

  static String _escape(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');
}

const String _kBadCode = '配对码不正确，请对照电脑屏幕重新输入。';
const String _kTooManyAttempts = '尝试次数过多，请在电脑上重新生成二维码。';
const String _kMissingFields = '请把服务器地址和用户名填写完整。';

/// Shared shell: one small stylesheet, no external assets, so the page renders
/// on a phone that has never seen our CDN (there isn't one).
const String _kShell = r'''<!doctype html>
<html lang="zh-CN"><head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="theme-color" content="#0E0E11">
<title>幕间 · 配对</title>
<style>
*{box-sizing:border-box}
body{margin:0;min-height:100vh;background:#0E0E11;color:#EFEDE7;
font:15px/1.55 -apple-system,BlinkMacSystemFont,"Segoe UI","PingFang SC","Microsoft YaHei",sans-serif;
display:flex;align-items:center;justify-content:center;padding:28px 20px}
.card{width:100%;max-width:400px}
.brand{font-size:13px;letter-spacing:.32em;color:#8A8A93;margin-bottom:22px}
h1{font-size:21px;font-weight:600;margin:0 0 8px}
.lead{color:#9A9AA4;margin:0 0 24px;font-size:14px}
label.f{display:block;margin-bottom:14px}
label.f span{display:block;font-size:12px;color:#8A8A93;margin-bottom:6px}
input[type=text],input[type=url],input[type=password]{width:100%;padding:13px 14px;border-radius:12px;
border:1px solid #2A2A31;background:#17171C;color:#EFEDE7;font-size:16px;outline:none}
input:focus{border-color:#5B5B68;background:#1D1D24}
.seg{display:flex;gap:8px;margin-bottom:18px}
.seg label{flex:1;position:relative;cursor:pointer}
.seg input{position:absolute;opacity:0;pointer-events:none}
.seg span{display:block;text-align:center;padding:11px 0;border-radius:11px;border:1px solid #2A2A31;
background:#17171C;color:#8A8A93;font-size:14px}
.seg input:checked+span{background:#EFEDE7;border-color:#EFEDE7;color:#0E0E11;font-weight:600}
button{width:100%;margin-top:6px;padding:15px;border:0;border-radius:13px;background:#EFEDE7;color:#0E0E11;
font-size:16px;font-weight:600;cursor:pointer}
button:active{opacity:.8}
.err{margin:0 0 16px;padding:11px 13px;border-radius:11px;background:#2A1416;color:#FF9AA2;font-size:13px}
.foot{margin-top:22px;color:#66666F;font-size:12px;text-align:center}
.code{font:600 34px/1 ui-monospace,SFMono-Regular,Menlo,monospace;letter-spacing:.28em;
text-align:center;margin:26px 0;color:#EFEDE7}
.addr{text-align:center;color:#8A8A93;font-size:13px;margin-bottom:26px;
font-family:ui-monospace,SFMono-Regular,Menlo,monospace}
.state{text-align:center;padding:34px 0}
.spin{width:26px;height:26px;margin:0 auto 18px;border-radius:50%;
border:2px solid #2A2A31;border-top-color:#EFEDE7;animation:r .9s linear infinite}
@keyframes r{to{transform:rotate(360deg)}}
.tick{font-size:40px;line-height:1;margin-bottom:14px;color:#8EE6A8}
</style></head><body><div class="card">__BODY__</div></body></html>''';

String _page(String body) => _kShell.replaceAll('__BODY__', body);

final String _kCodePage = _page(r'''<div class="brand">幕间</div>
<h1>输入配对码</h1>
<p class="lead">配对码显示在电脑或电视屏幕上。</p>
{{ERR}}
<div class="addr">{{ADDR}}</div>
<form method="post" action="/code">
  <label class="f"><span>6 位配对码</span>
    <input name="code" inputmode="numeric" pattern="[0-9]*" maxlength="6" autocomplete="one-time-code" required autofocus>
  </label>
  <button type="submit">继续</button>
</form>
<p class="foot">仅在同一局域网内有效</p>''');

final String _kPairPage = _page(r'''<div class="brand">幕间</div>
<h1>连接你的片库</h1>
<p class="lead">在手机上填写，电脑端会自动登录。</p>
{{ERR}}
<form method="post" action="/pair?t={{T}}">
  <div class="seg">
    <label><input type="radio" name="kind" value="emby" checked><span>Emby</span></label>
    <label><input type="radio" name="kind" value="jellyfin"><span>Jellyfin</span></label>
  </div>
  <label class="f"><span>服务器地址</span>
    <input name="url" type="text" inputmode="url" autocapitalize="off" autocorrect="off"
           placeholder="http://192.168.1.10:8096" required>
  </label>
  <label class="f"><span>用户名</span>
    <input name="user" type="text" autocapitalize="off" autocorrect="off" autocomplete="username" required>
  </label>
  <label class="f"><span>密码</span>
    <input name="pass" type="password" autocomplete="current-password">
  </label>
  <button type="submit">完成登录</button>
</form>
<p class="foot">仅在同一局域网内有效，{{MIN}} 分钟后自动失效</p>''');

final String _kWaitingPage = _page(r'''<div class="brand">幕间</div>
<div class="state">
  <div class="spin" id="spin"></div>
  <div id="msg">正在登录…</div>
</div>
<p class="foot">保持这一页打开</p>
<script>
var t = setInterval(function () {
  fetch('/result?t={{T}}', {cache: 'no-store'}).then(function (r) { return r.json(); }).then(function (d) {
    if (d.state === 'ok') {
      clearInterval(t);
      document.getElementById('spin').outerHTML = '<div class="tick">✓</div>';
      document.getElementById('msg').textContent = '已完成，可以关闭这一页';
    } else if (d.state === 'error') {
      clearInterval(t);
      location.href = '/pair?t={{T}}&e=' + encodeURIComponent(d.message || '登录失败');
    }
  }).catch(function () {});
}, 900);
</script>''');

final String _kGonePage = _page(r'''<div class="brand">幕间</div>
<h1>二维码已失效</h1>
<p class="lead">请在电脑或电视上重新生成。</p>''');

final String _kNotFoundPage = _page(r'''<div class="brand">幕间</div>
<h1>链接无效</h1>
<p class="lead">这个地址已经过期，请在设备上重新生成二维码。</p>''');
