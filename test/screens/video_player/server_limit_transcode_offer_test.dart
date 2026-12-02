import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/models/transcode_quality_preset.dart';
import 'package:plezy/screens/video_player/playback_failure_action.dart';

bool offers({
  bool isLive = false,
  bool serverSupportsTranscoding = true,
  TranscodeQualityPreset requestedPreset = TranscodeQualityPreset.original,
  bool fallbackAlreadyUsed = false,
}) {
  return offersServerLimitTranscode(
    isLive: isLive,
    serverSupportsTranscoding: serverSupportsTranscoding,
    requestedPreset: requestedPreset,
    fallbackAlreadyUsed: fallbackAlreadyUsed,
  );
}

void main() {
  test('an on-demand open at Original offers a transcode', () {
    expect(offers(), isTrue);
  });

  test('live TV gets no offer', () {
    expect(offers(isLive: true), isFalse);
  });

  // This file used to assert "a non-Plex item gets no offer", because the
  // forced-transcode request was Plex's decision and start handshake only.
  // Jellyfin and Emby now withhold EnableDirectPlay/EnableDirectStream on their
  // own PlaybackInfo negotiation, so `isPlexBacked` is gone from the policy:
  // the server's transcode capability decides the offer, not the backend.

  test('a server that cannot transcode gets no offer', () {
    expect(offers(serverSupportsTranscoding: false), isFalse);
  });

  test('a capped preset gets no offer', () {
    // The refused request was already a transcode: offering another one is a
    // retry of the same kind of request.
    for (final preset in TranscodeQualityPreset.values.where((p) => !p.isOriginal)) {
      expect(offers(requestedPreset: preset), isFalse, reason: preset.name);
    }
  });

  test('an item that already tried the transcode gets no second offer', () {
    expect(offers(fallbackAlreadyUsed: true), isFalse);
  });
}
