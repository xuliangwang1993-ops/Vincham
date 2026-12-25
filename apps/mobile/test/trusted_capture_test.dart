import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/bridge/generated/key_state.dart';
import 'package:soundtitle/pages/enroll_page.dart';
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

  group('EnrollPage trusted capture bridge', () {
    testWidgets('stays fail-closed when native bridge reports unavailable', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: EnrollPage(
            round: 1,
            coreReady: true,
            auditValid: true,
            keyState: KeyState.redDayOne,
            nativeCaptureStatus: TrustedCaptureStatus.unavailable,
          ),
        ),
      );
      expect(find.text('可信采集未接通'), findsOneWidget);
      expect(find.text('等待可信音频桥接'), findsOneWidget);
      final button = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('等待可信音频桥接'),
          matching: find.byType(FilledButton),
        ),
      );
      expect(button.onPressed, isNull);
    });

    testWidgets(
      'surfaces Rust error verbatim and displays real sample metrics on success',
      (tester) async {
        var calls = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: EnrollPage(
              round: 1,
              coreReady: true,
              auditValid: true,
              keyState: KeyState.redDayOne,
              nativeCaptureStatus: const TrustedCaptureStatus(
                available: true,
                hasMicPermission: true,
                sampleRateHz: 48000,
                quantizationBits: 16,
                reason: 'ready',
              ),
              onCaptureRound: (phraseId, roundNumber) async {
                calls += 1;
                if (calls == 1) {
                  return TrustedCaptureOutcome.failure(
                    'EchoContamination',
                    'echo contamination prevented voiceprint capture',
                  );
                }
                return const TrustedCaptureOutcome(
                  ok: true,
                  code: 'accepted',
                  message: 'ok',
                  echoClean: true,
                  voiceVerified: true,
                  sample: VoiceSamplePayload(
                    embedding: [0.5, 0.5],
                    embeddingVersion: 'st-acoustic-v1',
                    durationS: 3.0,
                    voicedS: 2.5,
                    snrDb: 22.0,
                    source: 'android_native_audio_record',
                    promptId: 'enroll-round-1',
                    originalSampleRateHz: 48000,
                    quantizationBits: 16,
                    vadResult: VadSummaryPayload(
                      totalFrames: 300,
                      voicedFrames: 250,
                      voiceprintEligibleFrames: 250,
                      semanticOnlyFrames: 0,
                      discardedFrames: 50,
                      voicedRatio: 0.8333,
                      passed: true,
                    ),
                    capturedAtMs: 1767225600000,
                  ),
                );
              },
            ),
          ),
        );

        expect(find.text('原生可信采集已就绪'), findsOneWidget);
        await tester.ensureVisible(find.text('开始第 1 轮可信采集'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('开始第 1 轮可信采集'));
        await tester.pumpAndSettle();
        expect(
          find.text('echo contamination prevented voiceprint capture'),
          findsOneWidget,
        );

        await tester.ensureVisible(find.text('开始第 1 轮可信采集'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('开始第 1 轮可信采集'));
        await tester.pumpAndSettle();
        expect(find.textContaining('48000 Hz / 16-bit'), findsOneWidget);
        expect(find.textContaining('VAD 通过'), findsOneWidget);
      },
    );
  });
}
