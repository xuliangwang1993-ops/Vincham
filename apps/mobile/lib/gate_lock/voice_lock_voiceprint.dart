import 'dart:typed_data';

import '../port/incoming_verification.dart';
import '../port/port_backend_client.dart';

enum VoiceprintOutcome {
  /// Voiceprint matched the enrolled speaker.
  matched,

  /// Voiceprint was checked and did not match.
  mismatched,

  /// Voiceprint could not be checked (no audio, not signed in, offline...).
  unavailable,
}

class VoiceprintCheck {
  const VoiceprintCheck(this.outcome, this.reason, {this.score});
  final VoiceprintOutcome outcome;
  final String reason;
  final double? score;
}

/// Checks whether the speaker of [wavBytes] is the enrolled user.
abstract class VoiceLockVoiceprint {
  Future<VoiceprintCheck> check(Uint8List? wavBytes, {String transcript = ''});
}

/// Always reports unavailable, with a reason.
class UnavailableVoiceprint implements VoiceLockVoiceprint {
  const UnavailableVoiceprint(this.reason);
  final String reason;

  @override
  Future<VoiceprintCheck> check(
    Uint8List? wavBytes, {
    String transcript = '',
  }) async => VoiceprintCheck(VoiceprintOutcome.unavailable, reason);
}

/// Uses the existing Port backend verification (`/api/verify/incoming`),
/// which runs STT, the SpeechBrain voiceprint and anti-spoofing.
///
/// The Port session token lives only inside the Port verify page today, so
/// unless a signed-in [client] is supplied this reports *unavailable* rather
/// than pretending the voiceprint matched.
class PortBackendVoiceprint implements VoiceLockVoiceprint {
  const PortBackendVoiceprint({this.client});

  final PortBackendClient? client;

  @override
  Future<VoiceprintCheck> check(
    Uint8List? wavBytes, {
    String transcript = '',
  }) async {
    final c = client;
    if (c == null || !c.isAuthenticated) {
      return const VoiceprintCheck(
        VoiceprintOutcome.unavailable,
        '未登录 Port，无法核对声纹',
      );
    }
    if (wavBytes == null || wavBytes.isEmpty) {
      return const VoiceprintCheck(
        VoiceprintOutcome.unavailable,
        '此平台无法取得录音，无法核对声纹',
      );
    }
    try {
      final result = await c.verifyIncoming(
        audioBytes: wavBytes,
        expectedCode: '',
        source: IncomingVerificationSource.voiceReadout,
      );
      if (result.voiceprintCode == 'unauthorized') {
        return VoiceprintCheck(
          VoiceprintOutcome.unavailable,
          result.voiceprintReason,
        );
      }
      if (result.voiceprintOk) {
        return VoiceprintCheck(
          VoiceprintOutcome.matched,
          result.voiceprintReason,
          score: result.voiceprintScore,
        );
      }
      if (result.voiceprintCode.isEmpty && result.voiceprintScore == null) {
        return VoiceprintCheck(
          VoiceprintOutcome.unavailable,
          result.voiceprintReason.isEmpty
              ? '声纹服务没有返回结果'
              : result.voiceprintReason,
        );
      }
      return VoiceprintCheck(
        VoiceprintOutcome.mismatched,
        result.voiceprintReason,
        score: result.voiceprintScore,
      );
    } on Object {
      return const VoiceprintCheck(VoiceprintOutcome.unavailable, '声纹服务连接失败');
    }
  }
}
