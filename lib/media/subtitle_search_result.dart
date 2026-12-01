/// One candidate returned by a server-side external subtitle provider search.
///
/// Both backends reach a provider through their own route — Plex proxies
/// OpenSubtitles via `/library/metadata/{id}/subtitles`, Jellyfin and Emby fan
/// out through their installed subtitle plugins via
/// `/Items/{id}/RemoteSearch/Subtitles/{language}` — and both answer with a
/// different payload. This type is the flat shape the UI consumes so the
/// search sheet never has to know which backend it is talking to.
///
/// It deliberately carries *display* fields plus one opaque [id]: the download
/// route takes only that id, and any provider-specific parameters stay private
/// to the client that produced the row.
class SubtitleSearchResult {
  /// Provider-scoped identity, passed back verbatim to the download route.
  /// Plex's provider `key`, Jellyfin's `RemoteSubtitleInfo.Id`.
  final String id;

  /// Primary line in the result list — usually the release/file name.
  final String title;

  /// Secondary line: provider, format, and popularity when the backend
  /// reports them. Empty when the backend offers nothing to add.
  final String description;

  /// ISO 639-1 code where the backend reports one, otherwise the language the
  /// caller asked for. Kept as-is (never re-derived from [description]) because
  /// it is handed straight back to the download route.
  final String language;

  /// File format hint (`srt`, `ass`, …). Advisory only — the server picks the
  /// final codec and reports the real one back in its stream list, which is
  /// why the caller must re-read tracks after a download instead of trusting
  /// this field.
  final String? format;

  /// 0–100 match confidence, normalised across backends so the list sorts and
  /// renders the same way. `null` when the backend does not score candidates.
  final double? score;

  /// The provider matched the file's own hash, not just its title.
  final bool perfectMatch;

  final bool hearingImpaired;
  final bool forced;

  const SubtitleSearchResult({
    required this.id,
    required this.title,
    this.description = '',
    required this.language,
    this.format,
    this.score,
    this.perfectMatch = false,
    this.hearingImpaired = false,
    this.forced = false,
  });
}
