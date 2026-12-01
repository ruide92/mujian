import '../../media/media_browser_dialect.dart';

/// One credential bundle submitted from the phone that scanned our QR.
///
/// The phone is only an input surface: it types the server address and
/// account into a page this app serves, and the desktop performs the actual
/// MediaBrowser authentication. Nothing leaves the LAN — the payload goes
/// straight from the phone's browser to our own `HttpServer`.
class PairingSubmission {
  const PairingSubmission({
    required this.dialect,
    required this.baseUrl,
    required this.username,
    required this.password,
  });

  final MediaBrowserDialect dialect;

  /// Whatever the user typed. Not yet normalized — the caller runs it through
  /// `JellyfinEndpointDiscovery.buildUserInputCandidates`, which also expands
  /// a bare host into the dialect's default ports.
  final String baseUrl;
  final String username;
  final String password;
}

/// Result the desktop reports back to the phone so the pairing page can show
/// either a checkmark or the same error the desktop is showing.
class PairingOutcome {
  const PairingOutcome.success()
    : ok = true,
      message = null;

  const PairingOutcome.failure(this.message) : ok = false;

  final bool ok;
  final String? message;
}

/// A live LAN pairing session: the QR target, the fallback code, and the
/// stream of submissions arriving from the phone.
abstract class PairingSession {
  /// Exactly what the QR encodes — `http://<lan-ip>:<port>/pair?t=<secret>`.
  String get pairUrl;

  /// `host:port` shown under the QR for manual entry.
  String get lanAddress;

  /// Six digits accepted on the bare `http://<lan-address>/` page, for when the
  /// QR is too small to scan or the camera refuses.
  String get code;

  DateTime get expiresAt;

  Duration get ttl;

  /// Emits once per submit. A failed attempt can be retried from the phone, so
  /// this is a broadcast stream that may fire more than once.
  Stream<PairingSubmission> get submissions;

  /// Reports the desktop-side authentication result so the page can react.
  /// A success closes the session.
  void reportOutcome(PairingOutcome outcome);

  Future<void> close();
}

/// Raised when the LAN listener cannot be created (no network, port blocked,
/// or a platform without `dart:io`).
class PairingException implements Exception {
  const PairingException(this.message);

  final String message;

  @override
  String toString() => 'PairingException: $message';
}
