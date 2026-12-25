import 'dart:convert';

import 'package:flutter/services.dart';

class VadSummaryPayload {
  const VadSummaryPayload({
    required this.totalFrames,
    required this.voicedFrames,
    required this.voiceprintEligibleFrames,
    required this.semanticOnlyFrames,
    required this.discardedFrames,
    required this.voicedRatio,
    required this.passed,
  });

  final int totalFrames;
  final int voicedFrames;
  final int voiceprintEligibleFrames;
  final int semanticOnlyFrames;
  final int discardedFrames;
  final double voicedRatio;
  final bool passed;

  factory VadSummaryPayload.fromJson(Map<String, dynamic> json) =>
      VadSummaryPayload(
        totalFrames: (json['total_frames'] as num?)?.toInt() ?? 0,
        voicedFrames: (json['voiced_frames'] as num?)?.toInt() ?? 0,
        voiceprintEligibleFrames:
            (json['voiceprint_eligible_frames'] as num?)?.toInt() ?? 0,
        semanticOnlyFrames:
            (json['semantic_only_frames'] as num?)?.toInt() ?? 0,
        discardedFrames: (json['discarded_frames'] as num?)?.toInt() ?? 0,
        voicedRatio: (json['voiced_ratio'] as num?)?.toDouble() ?? 0.0,
        passed: json['passed'] == true,
      );

  Map<String, dynamic> toJson() => {
    'total_frames': totalFrames,
    'voiced_frames': voicedFrames,
    'voiceprint_eligible_frames': voiceprintEligibleFrames,
    'semantic_only_frames': semanticOnlyFrames,
    'discarded_frames': discardedFrames,
    'voiced_ratio': voicedRatio,
    'passed': passed,
  };
}

/// Structured voiceprint sample payload produced by the native trusted capture bridge.
/// Raw PCM audio is never included.
class VoiceSamplePayload {
  const VoiceSamplePayload({
    required this.embedding,
    required this.embeddingVersion,
    required this.durationS,
    required this.voicedS,
    required this.snrDb,
    required this.source,
    required this.promptId,
    required this.originalSampleRateHz,
    required this.quantizationBits,
    required this.vadResult,
    required this.capturedAtMs,
  });

  final List<double> embedding;
  final String embeddingVersion;
  final double durationS;
  final double voicedS;
  final double snrDb;
  final String source;
  final String promptId;
  final int originalSampleRateHz;
  final int quantizationBits;
  final VadSummaryPayload vadResult;
  final int capturedAtMs;

  factory VoiceSamplePayload.fromJson(Map<String, dynamic> json) =>
      VoiceSamplePayload(
        embedding: [
          for (final v in (json['embedding'] as List<dynamic>? ?? const []))
            (v as num).toDouble(),
        ],
        embeddingVersion:
            (json['embedding_version'] as String?) ?? 'st-acoustic-v1',
        durationS: (json['duration_s'] as num?)?.toDouble() ?? 0.0,
        voicedS: (json['voiced_s'] as num?)?.toDouble() ?? 0.0,
        snrDb: (json['snr_db'] as num?)?.toDouble() ?? 0.0,
        source: (json['source'] as String?) ?? '',
        promptId: (json['prompt_id'] as String?) ?? '',
        originalSampleRateHz:
            (json['original_sample_rate_hz'] as num?)?.toInt() ?? 0,
        quantizationBits: (json['quantization_bits'] as num?)?.toInt() ?? 0,
        vadResult: VadSummaryPayload.fromJson(
          (json['vad_result'] as Map<String, dynamic>?) ?? const {},
        ),
        capturedAtMs: (json['captured_at_ms'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
    'embedding': embedding,
    'embedding_version': embeddingVersion,
    'duration_s': durationS,
    'voiced_s': voicedS,
    'snr_db': snrDb,
    'source': source,
    'prompt_id': promptId,
    'original_sample_rate_hz': originalSampleRateHz,
    'quantization_bits': quantizationBits,
    'vad_result': vadResult.toJson(),
    'captured_at_ms': capturedAtMs,
  };
}

class TrustedCaptureStatus {
  const TrustedCaptureStatus({
    required this.available,
    required this.hasMicPermission,
    required this.sampleRateHz,
    required this.quantizationBits,
    required this.reason,
  });

  final bool available;
  final bool hasMicPermission;
  final int sampleRateHz;
  final int quantizationBits;
  final String reason;

  static const TrustedCaptureStatus unavailable = TrustedCaptureStatus(
    available: false,
    hasMicPermission: false,
    sampleRateHz: 48000,
    quantizationBits: 16,
    reason: 'ffi requires trusted capture and secure storage',
  );
}

class TrustedCaptureOutcome {
  const TrustedCaptureOutcome({
    required this.ok,
    required this.code,
    required this.message,
    this.sample,
    this.echoClean = false,
    this.voiceVerified = false,
  });

  final bool ok;
  final String code;
  final String message;
  final VoiceSamplePayload? sample;
  final bool echoClean;
  final bool voiceVerified;

  factory TrustedCaptureOutcome.failure(String code, String message) =>
      TrustedCaptureOutcome(ok: false, code: code, message: message);
}

/// Platform channel facade for the native trusted capture bridge.
/// Never fabricates vectors, readiness, or success when the native bridge is absent.
abstract final class TrustedCaptureChannel {
  static const MethodChannel channel = MethodChannel(
    'com.soundtitle.soundtitle/platform',
  );

  static Future<TrustedCaptureStatus> getStatus() async {
    try {
      final raw = await channel.invokeMapMethod<String, dynamic>(
        'getTrustedCaptureStatus',
      );
      if (raw == null) return TrustedCaptureStatus.unavailable;
      return TrustedCaptureStatus(
        available: raw['available'] == true,
        hasMicPermission: raw['hasMicPermission'] == true,
        sampleRateHz: (raw['sampleRateHz'] as num?)?.toInt() ?? 48000,
        quantizationBits: (raw['quantizationBits'] as num?)?.toInt() ?? 16,
        reason:
            (raw['reason'] as String?) ??
            'ffi requires trusted capture and secure storage',
      );
    } on MissingPluginException {
      return TrustedCaptureStatus.unavailable;
    } on PlatformException catch (err) {
      return TrustedCaptureStatus(
        available: false,
        hasMicPermission: false,
        sampleRateHz: 48000,
        quantizationBits: 16,
        reason:
            err.message ?? 'ffi requires trusted capture and secure storage',
      );
    }
  }

  static Future<TrustedCaptureOutcome> captureEnrollmentRound({
    required String phraseId,
    required int roundNumber,
    int durationMs = 3000,
  }) async {
    try {
      final raw = await channel.invokeMapMethod<String, dynamic>(
        'startTrustedEnrollmentCapture',
        {
          'phraseId': phraseId,
          'roundNumber': roundNumber,
          'durationMs': durationMs,
        },
      );
      if (raw == null) {
        return TrustedCaptureOutcome.failure(
          'PermissionDenied',
          'ffi requires trusted capture and secure storage',
        );
      }
      if (raw['ok'] != true) {
        return TrustedCaptureOutcome.failure(
          (raw['code'] as String?) ?? 'PermissionDenied',
          (raw['message'] as String?) ??
              'ffi requires trusted capture and secure storage',
        );
      }
      final resultJson = raw['resultJson'] as String?;
      if (resultJson == null || resultJson.isEmpty) {
        return TrustedCaptureOutcome.failure(
          'Internal',
          'native bridge returned empty enrollment result',
        );
      }
      final decoded = jsonDecode(resultJson) as Map<String, dynamic>;
      final sampleJson = decoded['sample'] as Map<String, dynamic>?;
      if (sampleJson == null) {
        return TrustedCaptureOutcome.failure(
          'Internal',
          'native bridge result missing sample payload',
        );
      }
      return TrustedCaptureOutcome(
        ok: true,
        code: 'accepted',
        message: '第 $roundNumber 轮可信声纹采集已完成',
        sample: VoiceSamplePayload.fromJson(sampleJson),
        echoClean: decoded['echo_clean'] == true,
        voiceVerified: decoded['voice_verified'] == true,
      );
    } on MissingPluginException {
      return TrustedCaptureOutcome.failure(
        'PermissionDenied',
        'ffi requires trusted capture and secure storage',
      );
    } on PlatformException catch (err) {
      return TrustedCaptureOutcome.failure(
        err.code,
        err.message ?? 'ffi requires trusted capture and secure storage',
      );
    }
  }
}
