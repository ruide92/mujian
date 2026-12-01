import 'ids.dart';
import 'media_kind.dart';

/// How the server is delivering a stream to one device.
///
/// Deliberately coarser than either backend's vocabulary. Jellyfin reports
/// `DirectPlay` and `DirectStream` separately while Plex's `/status/sessions`
/// payload does not distinguish them at all — only whether a `TranscodeSession`
/// exists. Since the two values mean the same thing to a viewer ("the server is
/// not re-encoding this"), both collapse into [direct] rather than being
/// reported as `directPlay` on one backend and `unknown` on the other.
enum SessionPlayMethod { direct, transcode, unknown }

/// One playback session a server currently reports as active.
///
/// Read-only on purpose: nothing here can stop a stream yet, and the identity
/// fields are carried so a future "stop this" action would not have to re-query
/// to find the session again.
class ActiveSession {
  const ActiveSession({
    required this.serverId,
    this.serverName,
    required this.id,
    this.userName,
    this.deviceName,
    this.clientName,
    this.title,
    this.subtitle,
    this.itemId,
    this.kind = MediaKind.unknown,
    this.artworkPath,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.isPaused = false,
    this.playMethod = SessionPlayMethod.unknown,
    this.videoLabel,
    this.lastActivity,
    this.isLocal = false,
  });

  final ServerId serverId;
  final String? serverName;

  /// Server-side session identity — Plex `Session.id`, Jellyfin `SessionInfo.Id`.
  final String id;

  /// Who is watching. Null when the server does not name the account.
  final String? userName;

  /// Which device they are watching on (a phone name, a TV name, "Chrome").
  final String? deviceName;

  /// Which client app, when the server reports one separately from the device.
  final String? clientName;

  /// Now-playing title. For an episode this is the episode, not the series.
  final String? title;

  /// Series / album / season line, when the item has one.
  final String? subtitle;

  final String? itemId;

  /// What the now-playing item is, as far as the backend told us.
  ///
  /// Needed to open the item's detail page from a session row: the screen lays
  /// itself out differently per kind and would render a movie as an empty
  /// container if it were told nothing. [MediaKind.unknown] means the backend
  /// reported a type we do not model, and the row stays un-clickable rather
  /// than opening a page guessed at.
  final MediaKind kind;

  /// Backend-relative artwork path, resolved through the server's client
  /// (`MediaImageHelper.getOptimizedImageUrl` knows which endpoint to hit).
  final String? artworkPath;

  final Duration position;
  final Duration duration;

  final bool isPaused;
  final SessionPlayMethod playMethod;

  /// e.g. `1080p`. Null when neither backend volunteers a resolution.
  final String? videoLabel;

  final DateTime? lastActivity;

  /// The server calls this a LAN session (Plex `Session.location == 'lan'`).
  /// Jellyfin does not report location, so it stays false there.
  final bool isLocal;

  /// Fraction played, or null when the server reported no duration (live TV,
  /// a stream it has not probed).
  double? get progress {
    if (duration <= Duration.zero) return null;
    final ratio = position.inMilliseconds / duration.inMilliseconds;
    return ratio.clamp(0.0, 1.0);
  }

  Duration? get remaining {
    if (duration <= Duration.zero) return null;
    final left = duration - position;
    return left.isNegative ? Duration.zero : left;
  }

  /// The session is idle in every way a row can express it — used to skip rows
  /// that would say nothing.
  bool get hasIdentity => userName != null || deviceName != null || clientName != null;
}
