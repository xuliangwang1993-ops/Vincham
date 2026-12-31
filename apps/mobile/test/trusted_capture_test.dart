import 'package:flutter_test/flutter_test.dart';
import 'package:soundtitle/platform/trusted_capture_channel.dart';

void main() {
  group('VoiceSamplePayload', () {
    test('preserves all required quality and audio metadata fields', () {
      final json = <String, dynamic>{
        'embedding': [0.1, -0.2, 0.3],
        'embedding_version': 'st-acoustic-v1',
        'duration_s': 3.0,
        'voiced_s': 2.45,
        'snr_db': 24.5,
        'source': 'android_native_audio_record',
        'prompt_id': 'enroll-round-1',
        'original_sample_rate_hz': 48000,
        'quantization_bits': 16,
        'vad_result': {
          'total_frames': 300,
          'voiced_frames': 245,
          'voiceprint_eligible_frames': 240,
          'semantic_only_frames': 5,
          'discarded_frames': 55,
          'voiced_ratio': 0.8167,
          'passed': true,
        },
        'captured_at_ms': 1767225600000,
      };
      final sample = VoiceSamplePayload.fromJson(json);
      expect(sample.embedding, [0.1, -0.2, 0.3]);
      expect(sample.durationS, 3.0);
      expect(sample.voicedS, 2.45);
      expect(sample.snrDb, 24.5);
      expect(sample.source, 'android_native_audio_record');
      expect(sample.promptId, 'enroll-round-1');
      expect(sample.originalSampleRateHz, 48000);
      expect(sample.quantizationBits, 16);
      expect(sample.vadResult.passed, isTrue);
      expect(sample.vadResult.voiceprintEligibleFrames, 240);

      final out = sample.toJson();
      expect(out['original_sample_rate_hz'], 48000);
      expect(out['quantization_bits'], 16);
      expect((out['vad_result'] as Map<String, dynamic>)['passed'], isTrue);
    });
  });
}
