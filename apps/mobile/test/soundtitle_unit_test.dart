import 'package:flutter_test/flutter_test.dart';
import 'package:soundtitle/bridge/generated/gate.dart';
import 'package:soundtitle/bridge/generated/key_state.dart';
import 'package:soundtitle/util/soundtitle_format.dart';

void main() {
  group('key state labels', () {
    test('home labels cover red, green, suspended and revoked', () {
      expect(
        keyStateLabel(KeyState.greenActive, isGreen: true, coreReady: true),
        '绿钥匙',
      );
      expect(keyStateLabel(KeyState.redDayOne, coreReady: true), '红钥匙 · 受限');
      expect(keyStateLabel(KeyState.redDayOne, coreReady: false), '未连接');
      expect(keyStateLabel(KeyState.suspended), '已暂停');
      expect(keyStateLabel(KeyState.revoked), '已吊销');
      expect(keyStateLabel(KeyState.unregistered), '未登记');
      expect(keyStateLabel(null, isGreen: true), '绿钥匙');
    });

    test('gate labels keep their screen specific wording', () {
      expect(
        keyStateLabel(KeyState.greenActive, variant: KeyLabelVariant.gate),
        '绿钥匙 · 可申请 Gate',
      );
      expect(
        keyStateLabel(KeyState.redDayOne, variant: KeyLabelVariant.gate),
        '红钥匙 · 限低风险 denoise',
      );
      expect(
        keyStateLabel(KeyState.suspended, variant: KeyLabelVariant.gate),
        '已暂停 · 授权关闭',
      );
      expect(
        keyStateLabel(KeyState.revoked, variant: KeyLabelVariant.gate),
        '已吊销 · 只读',
      );
      expect(
        keyStateLabel(KeyState.unregistered, variant: KeyLabelVariant.gate),
        '未登记',
      );
      expect(
        keyStateLabel(null, isGreen: true, variant: KeyLabelVariant.gate),
        '绿钥匙策略就绪',
      );
      expect(keyStateLabel(null, variant: KeyLabelVariant.gate), '当前为红钥匙');
    });
  });

  group('formatLocalTime', () {
    test(
      'epoch milliseconds are converted to local time before formatting',
      () {
        final utc = DateTime.utc(2026, 11, 30, 12, 34, 56);
        final local = utc.toLocal();
        expect(
          formatLocalTime(utc.millisecondsSinceEpoch),
          formatLocalDateTime(local),
        );
      },
    );

    test('accepts int and BigInt timestamps with identical output', () {
      const millis = 1767225600000;
      final local = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
      final expected =
          '${local.year}-${_two(local.month)}-${_two(local.day)} '
          '${_two(local.hour)}:${_two(local.minute)}:${_two(local.second)}';
      expect(formatLocalTime(millis), expected);
      expect(formatLocalTime(BigInt.from(millis)), expected);
    });

    test('pads month, day, hour, minute and second', () {
      expect(
        formatLocalDateTime(DateTime(2026, 1, 2, 3, 4, 5)),
        '2026-01-02 03:04:05',
      );
    });
  });

  group('button availability and reasons', () {
    test('gate challenge waits for capture and transport readiness', () {
      expect(gateChallengeReady(null), isFalse);
      expect(gateChallengeReason(null), contains('未接入：可信采集桥未接通'));
      expect(
        gateChallengeButtonLabel(ready: false, requesting: false),
        '申请 Challenge（当前不可用）',
      );

      const noCapture = GateReadiness(
        transportReady: true,
        captureReady: false,
        activeChallenges: 0,
        activeTokens: 0,
        lowRiskDenoiseAllowed: true,
        greenOperationsAllowed: false,
      );
      expect(gateChallengeReady(noCapture), isFalse);
      expect(gateChallengeReason(noCapture), contains('captureReady=false'));
      expect(gateChallengeReason(noCapture), contains('transportReady=true'));
      expect(gateChallengeReason(noCapture), contains('可信采集桥未接通'));

      const noTransport = GateReadiness(
        transportReady: false,
        captureReady: true,
        activeChallenges: 0,
        activeTokens: 0,
        lowRiskDenoiseAllowed: true,
        greenOperationsAllowed: false,
      );
      expect(gateChallengeReady(noTransport), isFalse);
      expect(gateChallengeReason(noTransport), contains('captureReady=true'));
      expect(
        gateChallengeReason(noTransport),
        contains('transportReady=false'),
      );

      const ready = GateReadiness(
        transportReady: true,
        captureReady: true,
        activeChallenges: 0,
        activeTokens: 0,
        lowRiskDenoiseAllowed: true,
        greenOperationsAllowed: true,
      );
      expect(gateChallengeReady(ready), isTrue);
      expect(gateChallengeReason(ready), 'Challenge 不授权，授权仍需一次性校验。');
      expect(
        gateChallengeButtonLabel(ready: true, requesting: false),
        '申请 Challenge',
      );
      expect(
        gateChallengeButtonLabel(ready: true, requesting: true),
        '申请 Challenge 中',
      );
    });

    test('home primary action reports why it is unavailable', () {
      expect(
        homeActionUnavailableReason(
          state: KeyState.redDayOne,
          coreReady: true,
          auditValid: true,
          enrollmentAvailable: true,
        ),
        isNull,
      );
      expect(
        homeActionUnavailableReason(
          state: KeyState.redDayOne,
          coreReady: false,
          auditValid: true,
          enrollmentAvailable: true,
        ),
        'Rust Core 未初始化',
      );
      expect(
        homeActionUnavailableReason(
          state: KeyState.redDayOne,
          coreReady: true,
          auditValid: false,
          enrollmentAvailable: true,
        ),
        '审计链校验失败',
      );
      expect(
        homeActionUnavailableReason(
          state: KeyState.redDayOne,
          coreReady: true,
          auditValid: true,
          enrollmentAvailable: false,
        ),
        '注册待安全密钥接入',
      );
      expect(
        homeActionUnavailableReason(
          state: KeyState.suspended,
          coreReady: true,
          auditValid: true,
          enrollmentAvailable: true,
        ),
        '钥匙已暂停',
      );
      expect(
        homeActionUnavailableReason(
          state: KeyState.revoked,
          coreReady: true,
          auditValid: true,
          enrollmentAvailable: true,
        ),
        '钥匙已吊销',
      );
      expect(
        homeActionUnavailableReason(
          state: KeyState.unregistered,
          coreReady: true,
          auditValid: true,
          enrollmentAvailable: true,
        ),
        '尚未开始注册',
      );
    });

    test('home meter omits the denominator when the core has not answered', () {
      expect(
        homeMeterLabel(
          state: KeyState.redDayOne,
          isGreen: false,
          enrollmentAvailable: true,
          round: 2,
        ),
        '注册进度 2',
      );
    });

    test('home meter and audit labels stay unchanged', () {
      expect(
        homeMeterLabel(
          state: KeyState.redDayOne,
          isGreen: false,
          enrollmentAvailable: true,
          round: 2,
          requiredRounds: 5,
        ),
        '注册进度 2 / 5',
      );
      expect(
        homeMeterLabel(
          state: KeyState.suspended,
          isGreen: false,
          enrollmentAvailable: true,
          round: 2,
        ),
        '钥匙状态不可操作',
      );
      expect(
        homeAuditLabel(coreReady: true, auditValid: true, startupFailed: false),
        'SQLite 审计链一致',
      );
      expect(
        homeAuditLabel(
          coreReady: true,
          auditValid: false,
          startupFailed: false,
        ),
        '审计链校验失败',
      );
      expect(
        homeAuditLabel(
          coreReady: false,
          auditValid: false,
          startupFailed: true,
        ),
        '初始化失败，无法验证审计链',
      );
      expect(
        homeAuditSubtitle(coreReady: true, auditValid: true),
        'SQLite事件序列与 SHA-256 一致；外部回滚锚点未接入',
      );
    });
  });

  group('audit tail limit bounds', () {
    test('1 and 256 are accepted', () {
      expect(isValidAuditTailLimit(1), isTrue);
      expect(isValidAuditTailLimit(256), isTrue);
      expect(defaultAuditTailLimit, 50);
      expect(isValidAuditTailLimit(defaultAuditTailLimit), isTrue);
    });

    test('0, negative and over-limit values are rejected', () {
      expect(isValidAuditTailLimit(0), isFalse);
      expect(isValidAuditTailLimit(-1), isFalse);
      expect(isValidAuditTailLimit(maxAuditTailLimit + 1), isFalse);
      expect(isValidAuditTailLimit(1024), isFalse);
    });
  });

  group('small display helpers', () {
    test('hashPrefix keeps at most the requested prefix', () {
      expect(hashPrefix('abcdef0123456789'), 'abcdef012345');
      expect(hashPrefix('short'), 'short');
      expect(hashPrefix('abcdef', length: 3), 'abc');
      expect(hashPrefix('abcdef', length: 0), '');
    });

    test('totp remaining seconds rounds up and clamps at zero', () {
      expect(totpRemainingSeconds(0), 0);
      expect(totpRemainingSeconds(1), 1);
      expect(totpRemainingSeconds(1000), 1);
      expect(totpRemainingSeconds(1001), 2);
      expect(totpRemainingSeconds(-5), 0);
    });

    test('totp hear messages', () {
      expect(totpHearMessage('matched'), isNull);
      expect(totpHearMessage('complete'), isNull);
      expect(totpHearMessage('mismatch'), '读错一位，已从头开始');
      expect(totpHearMessage('expired'), '验证码已过期，已显示新码');
      expect(totpHearMessage('other'), '验证状态未知');
    });
  });
}

String _two(int value) => value.toString().padLeft(2, '0');
