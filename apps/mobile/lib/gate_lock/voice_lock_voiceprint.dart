import 'dart:typed_data';

import '../port/incoming_verification.dart';
import '../port/port_backend_client.dart';
import '../port/port_lock_verify.dart';
import 'port_lock_audio.dart';

enum VoiceprintOutcome {
  /// Voiceprint matched the enrolled speaker.
  matched,

  /// Voiceprint was checked and did not match.
  mismatched,

  /// Voiceprint could not be checked (no audio, not signed in, offline...).
  unavailable,
}

class VoiceprintCheck {
  const VoiceprintCheck(
    this.outcome,
    this.reason, {
    this.score,
    this.unlockGrant,
  });
  final VoiceprintOutcome outcome;
  final String reason;
  final double? score;

  /// Port-signed unlock grant for Gate Hub POST /api/unlock (when issued).
  final String? unlockGrant;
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

/// Maps a backend lock-verify answer to a voiceprint check. Never reports a
/// match unless the backend explicitly says matched.
VoiceprintCheck voiceprintFromLockResult(PortLockVerifyResult r) {
  if (r.httpStatus != 200) {
    return VoiceprintCheck(
      VoiceprintOutcome.unavailable,
      r.message.isEmpty ? '声纹服务连接失败' : r.message,
    );
  }
  switch (r.voiceprintStatus) {
    case 'matched':
      return VoiceprintCheck(
        VoiceprintOutcome.matched,
        r.voiceprintReason,
        score: r.voiceprintScore,
        unlockGrant: r.unlockGrant.isEmpty ? null : r.unlockGrant,
      );
    case 'mismatched':
      return VoiceprintCheck(
        VoiceprintOutcome.mismatched,
        r.padFlagged
            ? (r.voiceprintReason.isEmpty ? '防伪检测未通过' : r.voiceprintReason)
            : r.voiceprintReason,
        score: r.voiceprintScore,
      );
    default:
      return VoiceprintCheck(
        VoiceprintOutcome.unavailable,
        r.voiceprintReason.isEmpty ? '声纹服务没有返回结果' : r.voiceprintReason,
        score: r.voiceprintScore,
        unlockGrant: r.unlockGrant.isEmpty ? null : r.unlockGrant,
      );
  }
}

/// Checks the voiceprint through the Port backend `/api/lock/verify`, which
/// runs the SpeechBrain voiceprint and anti-spoofing for the enrolled subject.
///
/// Uses the shared Port session ([PortSessionStore]) so the lock can check the
/// voiceprint on every platform once the user has logged in to Port. Without a
/// session, without audio, or when the service is down it reports
/// *unavailable* ("声纹未核对") rather than pretending the voiceprint matched.
class PortBackendVoiceprint implements VoiceLockVoiceprint {
  const PortBackendVoiceprint({this.client, this.verifier});

  /// Optional explicit client (tests / callers holding their own session).
  final PortBackendClient? client;
  final PortLockAudioVerifier? verifier;

  @override
  Future<VoiceprintCheck> check(
    Uint8List? wavBytes, {
    String transcript = '',
  }) async {
    if (wavBytes == null || wavBytes.isEmpty) {
      return const VoiceprintCheck(
        VoiceprintOutcome.unavailable,
        '此平台无法取得录音，无法核对声纹',
      );
    }
    final c = client;
    if (c != null) {
      if (!c.isAuthenticated) {
        return const VoiceprintCheck(
          VoiceprintOutcome.unavailable,
          '未登录 Port，无法核对声纹',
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
    final v = verifier ?? PortLockAudioVerifier.instance;
    try {
      final r = await v.verify(wavBytes);
      if (r == null) {
        return const VoiceprintCheck(
          VoiceprintOutcome.unavailable,
          '未登录 Port，无法核对声纹',
        );
      }
      return voiceprintFromLockResult(r);
    } on Object {
      return const VoiceprintCheck(VoiceprintOutcome.unavailable, '声纹服务连接失败');
    }
  }
}
