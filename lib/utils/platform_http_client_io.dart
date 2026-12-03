import 'dart:async';
import 'dart:io' show HttpClient, Platform;

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:win_http/win_http.dart';

import 'app_logger.dart';
import 'happy_eyeballs.dart';
import 'managed_http_client.dart';
import 'media_server_timeouts.dart';
import 'private_network.dart';

final Set<String> _loggedPlatformClients = <String>{};

void _logPlatformClient(String platform, String client) {
  if (!_loggedPlatformClients.add(client)) return;
  appLogger.i('Platform HTTP client', error: {'platform': platform, 'client': client});
}

/// dart:io leaves TCP connects unbounded (Darwin retries SYNs for ~75 s) and
/// `package:http` cannot abort a request whose connection is still being
/// established, so every IOClient gets an explicit connect bound and
/// permission to force-close after a failed drain (#1972). The bound covers
/// only reaching the server: `Client.send` then waits for response headers,
/// which is the server's think time and the caller's deadline to set.
///
/// The pool is always widened. Every surface that matters fans out — Plex and
/// Jellyfin home loads, artwork rails, tracker and Seerr traffic all issue
/// several concurrent requests per pass — and dart:io's default of 6
/// connections per host queues them. On a 60-way artwork fan-out, 12
/// connections measured ~4x the default's throughput on Linux and ~2x on
/// Android.
///
/// The idle timeout has to stay below the server's keep-alive, because dart:io
/// never resends a request that fails on a reused connection
/// (dart-lang/sdk#21798). Plex sends `Keep-Alive: timeout=20`, and over TLS it
/// stops answering an idle connection at 20 s but closes it only ~3 s later.
/// Every request the pool hands that connection in between fails with
/// "Connection closed before full header was received"; at 90 s that blanked
/// whole rows of posters (#2670). Retiring connections at 15 s, before Plex
/// does, costs a handshake only after a lull, never inside a fan-out.
ManagedHttpClient _createIoClient(String debugLabel, Duration connectTimeout) {
  final httpClient = HttpClient()
    ..connectionTimeout = connectTimeout
    ..maxConnectionsPerHost = 12
    ..idleTimeout = const Duration(seconds: 15)
    ..connectionFactory = happyEyeballsConnectionFactory;
  return ManagedHttpClient(IOClient(httpClient), debugLabel: debugLabel, forceCloseOnDrainTimeout: true);
}

/// Windows sessions, split by whether the destination can only be reached on
/// this machine's own network.
///
/// The Windows transport exists for the system proxy and the Schannel trust
/// store (see [createPlatformClient]), and the proxy is right for internet
/// servers. It is wrong for everything else: a LAN or mesh media server is by
/// definition reachable without one, and a proxy that cannot route the address
/// turns it into a failed connection. Clash Verge / mihomo in system-proxy mode
/// accepts the socket, fails to reach `100.66.222.41:6908`, and answers
/// `502` after its own connect timeout, so the app reports an unreachable
/// server while a direct request from the same shell answers in 30 ms.
///
/// Sessions are per-destination rather than per-client because the system proxy
/// is resolved once per WinHTTP session: the only way to bypass it for some
/// requests and not others is to hold a session for each side.
class _PrivateHostProxyBypassClient extends http.BaseClient {
  _PrivateHostProxyBypassClient(this._proxied, this._direct);

  final http.Client _proxied;
  final http.Client _direct;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final host = normalizeHost(request.url.host);
    final client = isLocalOrPrivateHost(host) ? _direct : _proxied;
    return client.send(request);
  }

  @override
  void close() {
    // Both sessions own sockets; a close that skips either leaks the ones the
    // app never used again.
    for (final client in [_proxied, _direct]) {
      try {
        client.close();
      } catch (e, st) {
        appLogger.w('HTTP session close failed', error: e, stackTrace: st);
      }
    }
  }
}

/// Every platform except Windows runs on the tuned dart:io client.
///
/// Windows keeps WinHTTP for the system proxy and the Schannel trust store,
/// minus the proxy for private destinations — see
/// [_PrivateHostProxyBypassClient]. Its `WINHTTP_OPTION_IPV6_FAST_FALLBACK`
/// (#1128) is what [happyEyeballsConnectionFactory] now supplies everywhere
/// else.
///
/// Cronet and NSURLSession used to serve Android and Apple here. Both were
/// measured slower than this client on the request shapes Plezy actually
/// issues — Cronet by ~10x on LAN body throughput — so neither survived; see
/// issue #2140.
///
/// Both transports bound only the connect, to [connectTimeout]. Waiting on
/// the server is left to the caller's deadlines, as dart:io already does:
/// WinHTTP's own 30 s per-read default would otherwise cut a slow server's
/// answer short and surface it as a connection error, which endpoint failover
/// reads as a dead endpoint (#2581).
http.Client createPlatformClient({Duration connectTimeout = MediaServerTimeouts.connect}) {
  if (Platform.isWindows) {
    WinHttpClient? proxied;
    WinHttpClient? direct;
    try {
      proxied = _createWinHttpClient(connectTimeout, WinHttpAccessType.automatic);
      try {
        direct = _createWinHttpClient(connectTimeout, WinHttpAccessType.noProxy);
      } catch (e, st) {
        // Keep serving private hosts through the proxy rather than failing to
        // start: a proxy that does route them is still better than no client.
        appLogger.w('WinHttp direct session init failed, private hosts use the proxy', error: e, stackTrace: st);
      }
      final client = direct == null
          ? proxied
          : _PrivateHostProxyBypassClient(proxied, direct);
      _logPlatformClient('windows', direct == null ? 'WinHttpClient' : 'WinHttpClient (direct for private hosts)');
      return ManagedHttpClient(client, debugLabel: 'WinHttpClient');
    } catch (e, st) {
      proxied?.close();
      direct?.close();
      appLogger.w('WinHttpClient init failed, falling back to IOClient', error: e, stackTrace: st);
      _logPlatformClient('windows', 'IOClient (fallback)');
      return _createIoClient('IOClient (fallback)', connectTimeout);
    }
  }
  _logPlatformClient(Platform.operatingSystem, 'IOClient');
  return _createIoClient('IOClient', connectTimeout);
}

WinHttpClient _createWinHttpClient(Duration connectTimeout, WinHttpAccessType accessType) {
  return WinHttpClient.fromConfiguration(
    WinHttpClientConfiguration(
      connectTimeout: connectTimeout,
      // A zero receive timeout is WinHTTP's "wait indefinitely".
      receiveTimeout: Duration.zero,
      accessType: accessType,
    ),
  );
}
