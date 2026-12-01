part of '../../jellyfin_client.dart';

/// Server-wide playback sessions for both MediaBrowser dialects.
///
/// `GET /Sessions` answers for *every* client the server knows about, including
/// idle ones that merely have the app open, so the list is filtered down to rows
/// that carry a `NowPlayingItem`. Leaving the idle rows in would make an empty
/// house look busy.
///
/// The route needs an administrator to see other users' sessions; a normal
/// account gets its own back. That is the server's decision, not an error here —
/// the rows it does return are rendered as-is.
mixin _JellyfinSessionMethods on _JellyfinClientInternals {
  @override
  Future<List<ActiveSession>> fetchActiveSessions() async {
    if (isOfflineMode) return const [];

    final response = await _http.get('/Sessions');
    // Best-effort by contract: 403 (non-admin asking for the server-wide list)
    // and 404 (an Emby build with the route disabled) both degrade to "nothing
    // to show" rather than surfacing an error the user cannot act on.
    if (response.statusCode == 403 || response.statusCode == 404) return const [];
    throwIfHttpError(response);

    final data = response.data;
    if (data is! List) return const [];

    final sessions = <ActiveSession>[];
    for (final raw in data) {
      if (raw is! Map<String, dynamic>) continue;
      final session = _sessionFromJellyfin(raw);
      if (session != null) sessions.add(session);
    }
    return sessions;
  }

  /// Ask the server to stop one session.
  ///
  /// Jellyfin and Emby both model this as a playback command rather than a
  /// session delete: `POST /Sessions/{id}/Playing/Stop`. There is no
  /// "terminate" route, and `DELETE /Sessions/{id}` would remove the *session
  /// entry*, not stop playback — different effect, and not what the row means.
  ///
  /// A 404 counts as done: the session ended between our poll and the tap, so
  /// the state the caller asked for is the state the server is already in.
  @override
  Future<bool> terminateSession(String sessionId) async {
    if (isOfflineMode) return false;
    final response = await _http.post('/Sessions/${_segment(sessionId)}/Playing/Stop');
    if (response.statusCode == 404) return true;
    throwIfHttpError(response);
    return true;
  }

  ActiveSession? _sessionFromJellyfin(Map<String, dynamic> row) {
    final item = row['NowPlayingItem'];
    // An idle client — app open, nothing playing — is not a session worth a row.
    if (item is! Map<String, dynamic>) return null;

    final id = (row['Id']?.toString() ?? '').trim();
    if (id.isEmpty) return null;

    final playState = row['PlayState'];
    final playStateMap = playState is Map<String, dynamic> ? playState : const <String, dynamic>{};

    final itemId = (item['Id']?.toString() ?? '').trim();
    final type = item['Type']?.toString();

    final position = _ticksToDuration(playStateMap['PositionTicks']);
    var duration = _ticksToDuration(item['RunTimeTicks']);
    if (duration == Duration.zero) {
      // Live TV and some strm-backed items carry no runtime on the item itself;
      // the media source knows better when the server probed it.
      final sources = item['MediaSources'];
      if (sources is List && sources.isNotEmpty && sources.first is Map<String, dynamic>) {
        duration = _ticksToDuration((sources.first as Map<String, dynamic>)['RunTimeTicks']);
      }
    }

    final seriesName = _trim(item['SeriesName']);
    final seasonName = _trim(item['SeasonName']);
    final albumName = _trim(item['Album']);
    final subtitle = switch (type) {
      'Episode' => [seriesName, seasonName].whereType<String>().join(' · '),
      'Audio' => [albumName, seriesName].whereType<String>().join(' · '),
      _ => '',
    };

    return ActiveSession(
      serverId: serverId,
      serverName: serverName,
      id: id,
      userName: _trim(row['UserName']),
      deviceName: _trim(row['DeviceName']),
      clientName: _trim(row['Client']),
      title: _trim(item['Name']),
      subtitle: subtitle.isEmpty ? null : subtitle,
      itemId: itemId.isEmpty ? null : itemId,
      kind: _mediaKind(type),
      artworkPath: _jellyfinArtworkPath(item),
      position: position,
      duration: duration,
      isPaused: playStateMap['IsPaused'] == true,
      playMethod: _playMethod(row['PlayMethod']),
      videoLabel: _jellyfinResolutionLabel(item, row),
      lastActivity: DateTime.tryParse(row['LastActivityDate']?.toString() ?? '')?.toLocal(),
    );
  }

  /// Prefer the item's own primary image (a poster for a movie, a still for an
  /// episode when one was extracted); fall back to the parent's thumb, which is
  /// the series backdrop and always exists for an episode.
  String? _jellyfinArtworkPath(Map<String, dynamic> item) {
    final itemId = (item['Id']?.toString() ?? '').trim();
    final tags = item['ImageTags'];
    if (itemId.isNotEmpty && tags is Map && tags['Primary'] != null) {
      return '/Items/${Uri.encodeComponent(itemId)}/Images/Primary?tag=${Uri.encodeComponent(tags['Primary'].toString())}';
    }
    final parentId = (item['ParentThumbItemId']?.toString() ?? '').trim();
    final parentTag = item['ParentThumbImageTag']?.toString();
    if (parentId.isNotEmpty && parentTag != null && parentTag.isNotEmpty) {
      return '/Items/${Uri.encodeComponent(parentId)}/Images/Thumb?tag=${Uri.encodeComponent(parentTag)}';
    }
    return null;
  }

  /// `BaseItemKind` → our neutral kinds. Anything outside the table stays
  /// [MediaKind.unknown], which is what keeps a stray type from opening a
  /// detail page that cannot lay itself out.
  static MediaKind _mediaKind(String? type) => switch (type) {
    'Movie' => MediaKind.movie,
    'Series' => MediaKind.show,
    'Season' => MediaKind.season,
    'Episode' => MediaKind.episode,
    'BoxSet' => MediaKind.collection,
    'Playlist' => MediaKind.playlist,
    'MusicArtist' => MediaKind.artist,
    'MusicAlbum' => MediaKind.album,
    'Audio' || 'AudioBook' => MediaKind.track,
    'Video' => MediaKind.clip,
    'Photo' => MediaKind.photo,
    'Folder' || 'CollectionFolder' => MediaKind.folder,
    _ => MediaKind.unknown,
  };

  /// `DirectPlay` and `DirectStream` both mean "the server is not re-encoding",
  /// which is the only distinction the UI draws.
  static SessionPlayMethod _playMethod(Object? raw) {
    return switch (raw?.toString()) {
      'Transcode' => SessionPlayMethod.transcode,
      'DirectPlay' || 'DirectStream' => SessionPlayMethod.direct,
      _ => SessionPlayMethod.unknown,
    };
  }

  /// Resolution of the stream actually being served: the transcode target when
  /// transcoding, otherwise the video stream's own height.
  static String? _jellyfinResolutionLabel(Map<String, dynamic> item, Map<String, dynamic> row) {
    final transcoding = row['TranscodingInfo'];
    if (transcoding is Map<String, dynamic>) {
      final height = flexibleInt(transcoding['Height']);
      if (height != null && height > 0) return '${height}p';
    }
    final sources = item['MediaSources'];
    if (sources is List && sources.isNotEmpty && sources.first is Map<String, dynamic>) {
      final streams = (sources.first as Map<String, dynamic>)['MediaStreams'];
      if (streams is List) {
        for (final stream in streams) {
          if (stream is! Map<String, dynamic> || stream['Type'] != 'Video') continue;
          final height = flexibleInt(stream['Height']);
          if (height != null && height > 0) return '${height}p';
        }
      }
    }
    return null;
  }

  static Duration _ticksToDuration(Object? raw) {
    final ticks = flexibleInt(raw);
    if (ticks == null || ticks <= 0) return Duration.zero;
    // 10,000 ticks per millisecond.
    return Duration(milliseconds: ticks ~/ 10000);
  }

  static String? _trim(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
