import '../models/audio_quality_preset.dart';
import '../models/transcode_quality_preset.dart';

/// Whether a Jellyfin/Emby open should keep its Original output.
///
/// `false` means the negotiation asks the server to encode: it caps the stream
/// at the preset's bitrate and withholds direct play, so the answer carries a
/// `TranscodingUrl` instead of the file.
///
/// [forceTranscode] exists for the HTTP 500 recovery. The server refused to
/// serve the file itself, and the preset on that request is still Original, so
/// without this the negotiation would report `SupportsDirectPlay` again and hand
/// back the exact URL that just failed.
///
/// Tracks ignore [forceTranscode]: the recovery is about a video file the server
/// refused to stream over `Static=true`, and audio has no such ceiling to
/// withhold. A track keeps its own [audioPreset] decision.
///
/// Lives here rather than inline in the client so the Original/forced/capped
/// matrix can be tested without an HTTP negotiation.
bool jellyfinKeepsOriginalOutput({
  required bool isTrack,
  required AudioQualityPreset audioPreset,
  required TranscodeQualityPreset preset,
  required bool forceTranscode,
}) {
  if (isTrack) return audioPreset.isOriginal;
  return preset.isOriginal && !forceTranscode;
}
