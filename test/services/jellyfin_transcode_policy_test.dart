import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/models/audio_quality_preset.dart';
import 'package:plezy/models/transcode_quality_preset.dart';
import 'package:plezy/services/jellyfin_transcode_policy.dart';

bool keeps({
  bool isTrack = false,
  AudioQualityPreset audioPreset = AudioQualityPreset.original,
  TranscodeQualityPreset preset = TranscodeQualityPreset.original,
  bool forceTranscode = false,
}) => jellyfinKeepsOriginalOutput(
  isTrack: isTrack,
  audioPreset: audioPreset,
  preset: preset,
  forceTranscode: forceTranscode,
);

void main() {
  group('video', () {
    test('an Original open keeps Original', () {
      expect(keeps(), isTrue);
    });

    test('a forced transcode at Original drops Original', () {
      // The whole point of the HTTP 500 recovery: the preset is still Original,
      // but asking for Original again would hand back the URL that just failed.
      expect(keeps(forceTranscode: true), isFalse);
    });

    test('a capped preset never keeps Original', () {
      for (final preset in TranscodeQualityPreset.values.where((p) => !p.isOriginal)) {
        expect(keeps(preset: preset), isFalse, reason: preset.name);
        expect(keeps(preset: preset, forceTranscode: true), isFalse, reason: '${preset.name} forced');
      }
    });
  });

  group('track', () {
    test('a track keeps its own Original decision', () {
      expect(keeps(isTrack: true), isTrue);
    });

    test('forceTranscode does not touch tracks', () {
      // The recovery is about a video file the server would not stream over
      // Static=true; audio has no such ceiling to withhold.
      expect(keeps(isTrack: true, forceTranscode: true), isTrue);
    });

    test('a capped audio preset transcodes regardless of forceTranscode', () {
      for (final audio in AudioQualityPreset.values.where((p) => !p.isOriginal)) {
        expect(keeps(isTrack: true, audioPreset: audio), isFalse, reason: audio.name);
        expect(keeps(isTrack: true, audioPreset: audio, forceTranscode: true), isFalse, reason: audio.name);
      }
    });
  });
}
