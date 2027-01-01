import '../bridge/generated/gate.dart';
import '../bridge/generated/key_state.dart';

/// Which screen's wording a key state label belongs to.
enum KeyLabelVariant { home, gate }

/// Human-readable key state label. Keeps the exact copy of both screens.
String keyStateLabel(
  KeyState? state, {
  bool isGreen = false,
  bool coreReady = false,
  KeyLabelVariant variant = KeyLabelVariant.home,
}) {
  if (variant == KeyLabelVariant.gate) {
    switch (state) {
      case KeyState.greenActive:
        return '绿钥匙 · 可申请 Gate';
      case KeyState.redDayOne:
        return '红钥匙 · 限低风险 denoise';
      case KeyState.suspended:
        return '已暂停 · 授权关闭';
      case KeyState.revoked:
        return '已吊销 · 只读';
      case KeyState.unregistered:
        return '未登记';
      case null:
        return isGreen ? '绿钥匙策略就绪' : '当前为红钥匙';
    }
  }
  if (state == KeyState.suspended) return '已暂停';
  if (state == KeyState.revoked) return '已吊销';
  if (state == KeyState.unregistered) return '未登记';
  if (isGreen) return '绿钥匙';
  return coreReady ? '红钥匙 · 受限' : '未连接';
}

/// Why the home primary action is disabled, or null when it can be used.
String? homeActionUnavailableReason({
  required KeyState state,
  required bool coreReady,
  required bool auditValid,
  required bool enrollmentAvailable,
}) {
  if (state == KeyState.suspended) return '钥匙已暂停';
  if (state == KeyState.revoked) return '钥匙已吊销';
  if (state == KeyState.unregistered) return '尚未开始注册';
  if (!coreReady) return 'Rust Core 未初始化';
  if (!auditValid) return '审计链校验失败';
  if (!enrollmentAvailable) return '注册待安全密钥接入';
  return null;
}

/// Home enrollment meter label.
String homeMeterLabel({
  required KeyState state,
  required bool isGreen,
  required bool enrollmentAvailable,
  required int round,
  int? requiredRounds,
}) {
  if (isGreen) return '注册完成';
  if (state == KeyState.suspended || state == KeyState.revoked) {
    return '钥匙状态不可操作';
  }
  if (state == KeyState.unregistered) return '尚未开始注册';
  if (enrollmentAvailable) {
    return requiredRounds == null || requiredRounds == 0
        ? '注册进度 $round'
        : '注册进度 $round / $requiredRounds';
  }
  return '注册待安全密钥接入';
}

/// Home audit status label.
String homeAuditLabel({
  required bool coreReady,
  required bool auditValid,
  required bool startupFailed,
}) {
  if (coreReady && auditValid) return 'SQLite 审计链一致';
  if (startupFailed) return '初始化失败，无法验证审计链';
  if (coreReady) return '审计链校验失败';
  return '审计链待验证';
}

/// Home audit status subtitle.
String homeAuditSubtitle({required bool coreReady, required bool auditValid}) {
  if (coreReady && auditValid) {
    return 'SQLite事件序列与 SHA-256 一致；外部回滚锚点未接入';
  }
  if (coreReady) return '未通过校验，授权保持关闭';
  return 'Rust Core 未初始化，尚无审计校验结果';
}

/// Gate Challenge needs both trusted capture and transport.
bool gateChallengeReady(GateReadiness? readiness) =>
    readiness != null && readiness.captureReady && readiness.transportReady;

/// Why the Gate Challenge button is unavailable or a cautionary hint.
String gateChallengeReason(GateReadiness? readiness) {
  if (readiness == null) {
    return '未接入：可信采集桥未接通，无法申请 Challenge。';
  }
  if (!readiness.captureReady || !readiness.transportReady) {
    return '当前不可用：captureReady=${readiness.captureReady}，'
        'transportReady=${readiness.transportReady}；可信采集桥未接通。';
  }
  return 'Challenge 不授权，授权仍需一次性校验。';
}

/// Label for the Gate Challenge button.
String gateChallengeButtonLabel({
  required bool ready,
  required bool requesting,
}) {
  if (!ready) return '申请 Challenge（当前不可用）';
  return requesting ? '申请 Challenge 中' : '申请 Challenge';
}

/// Rust Core `get_audit_tail` limit bounds.
const int minAuditTailLimit = 1;
const int maxAuditTailLimit = 256;
const int defaultAuditTailLimit = 50;

/// Whether a limit is accepted by the Rust audit tail FFI.
bool isValidAuditTailLimit(int limit) =>
    limit >= minAuditTailLimit && limit <= maxAuditTailLimit;

/// Formats an epoch timestamp (int or BigInt) in the device local timezone.
String formatLocalTime(Object timestampMs) {
  final int millis = timestampMs is BigInt
      ? timestampMs.toInt()
      : timestampMs as int;
  final local = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
  return formatLocalDateTime(local);
}

/// Formats an already-local DateTime as `YYYY-MM-DD HH:mm:ss`.
String formatLocalDateTime(DateTime local) {
  String twoDigits(int value) => value.toString().padLeft(2, '0');
  return '${local.year}-${twoDigits(local.month)}-${twoDigits(local.day)} '
      '${twoDigits(local.hour)}:${twoDigits(local.minute)}:'
      '${twoDigits(local.second)}';
}

/// First [length] characters of an audit event hash.
String hashPrefix(String eventHash, {int length = 12}) {
  if (length <= 0) return '';
  return eventHash.length <= length
      ? eventHash
      : eventHash.substring(0, length);
}

/// Remaining seconds for a TOTP code, rounded up and never negative.
int totpRemainingSeconds(int remainingMs) {
  final seconds = (remainingMs + 999) ~/ 1000;
  return seconds < 0 ? 0 : seconds;
}

/// Error message produced by a digit-read status, or null on success.
String? totpHearMessage(String status) => switch (status) {
  'matched' || 'complete' => null,
  'mismatch' => '读错一位，已从头开始',
  'expired' => '验证码已过期，已显示新码',
  _ => '验证状态未知',
};
