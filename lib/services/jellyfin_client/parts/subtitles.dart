part of '../../jellyfin_client.dart';

/// External subtitle provider search for both MediaBrowser dialects.
///
/// Jellyfin and Emby answer the same two routes — `/Items/{id}/RemoteSearch/
/// Subtitles/{language}` to list candidates and `POST …/{subtitleId}` to fetch
/// one — which fan out to whichever subtitle provider plugins the *server* has
/// installed. Open Subtitles is the one almost everybody configures; Bazarr and
/// the rest write sidecar files instead and never appear here.
///
/// The client holds no provider credentials of its own. A server with no plugin
/// configured answers with an empty array, and that is a configuration gap on
/// the server, not a failure of this call.
mixin _JellyfinSubtitleMethods on _JellyfinClientInternals {
  @override
  Future<List<SubtitleSearchResult>> searchExternalSubtitles(
    String itemId, {
    required String language,
    String? title,
  }) async {
    if (isOfflineMode) return const [];
    // The route is keyed on the three-letter ISO 639-2 code while the UI speaks
    // 639-1, so translate before calling. A code with no 639-2 mapping is passed
    // through unchanged: the server, not this client, decides what it accepts.
    final code = LanguageCodes.getIso6392Code(language) ?? language;
    final response = await _http.get('/Items/${_segment(itemId)}/RemoteSearch/Subtitles/${_segment(code)}');
    throwIfHttpError(response);

    final data = response.data;
    // Neither dialect documents a [title] parameter on this route; the provider
    // searches under the item's own metadata.
    if (data is! List) return const [];

    final rows = <SubtitleSearchResult>[];
    for (final raw in data) {
      if (raw is! Map<String, dynamic>) continue;
      final row = _neutralRemoteSubtitle(raw, language);
      if (row != null) rows.add(row);
    }
    return rows;
  }

  @override
  Future<bool> downloadExternalSubtitle(String itemId, SubtitleSearchResult result) async {
    final response = await _http.post('/Items/${_segment(itemId)}/RemoteSearch/Subtitles/${_segment(result.id)}');
    throwIfHttpError(response);
    // Attaching a stream invalidates the cached item, and the player re-reads
    // the track list as soon as this returns. Best-effort: a stale cache entry
    // only means the new track shows up after the next refresh.
    try {
      await cache.deleteForItem(ServerId(cacheServerId), itemId);
    } catch (e, st) {
      appLogger.w('Jellyfin subtitle download cache invalidation failed', error: e, stackTrace: st);
    }
    return response.statusCode >= 200 && response.statusCode < 300;
  }

  /// `RemoteSubtitleInfo` → neutral row.
  ///
  /// A row without an `Id` is unusable — the download route has nothing to
  /// address — so it is dropped rather than rendered as a dead entry.
  SubtitleSearchResult? _neutralRemoteSubtitle(Map<String, dynamic> row, String requestedLanguage) {
    final id = row['Id']?.toString();
    if (id == null || id.isEmpty) return null;

    final name = (row['Name']?.toString() ?? '').trim();
    final provider = (row['ProviderName']?.toString() ?? '').trim();
    final format = (row['Format']?.toString() ?? '').trim();

    final downloads = row['DownloadCount'];
    final downloadLabel = downloads is num && downloads > 0 ? '${_compactSubtitleCount(downloads)}↓' : null;

    final description = [
      if (provider.isNotEmpty) provider,
      if (format.isNotEmpty) format,
      ?downloadLabel,
    ].join(' · ');

    // `CommunityRating` is the provider's 0–10 score. Scale it to the 0–100
    // range Plex reports so the result list formats identically on every backend.
    final rating = row['CommunityRating'];
    final score = rating is num ? rating.toDouble() * 10 : null;

    return SubtitleSearchResult(
      id: id,
      title: name.isNotEmpty ? name : (provider.isNotEmpty ? provider : id),
      description: description,
      language: LanguageCodes.getIso6391Code(row['Language']?.toString() ?? '') ?? requestedLanguage,
      format: format.isEmpty ? null : format.toLowerCase(),
      score: score,
      perfectMatch: row['IsHashMatch'] == true,
      hearingImpaired: row['HearingImpaired'] == true,
      forced: row['Forced'] == true,
    );
  }
}

/// `1234` → `1.2k`. Compact because it sits inside a single-line subtitle next
/// to the provider and format.
String _compactSubtitleCount(num value) {
  if (value < 1000) return value.round().toString();
  final thousands = value / 1000;
  if (thousands < 100) {
    final fixed = thousands.toStringAsFixed(1);
    return fixed.endsWith('.0') ? '${thousands.round()}k' : '${fixed}k';
  }
  return '${thousands.round()}k';
}
