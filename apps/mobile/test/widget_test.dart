import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/app.dart';
import 'package:soundtitle/pages/audit_page.dart';
import 'package:soundtitle/pages/home_page.dart';
import 'package:soundtitle/pages/settings_page.dart';
import 'package:soundtitle/pages/gate_page.dart';
import 'package:soundtitle/pages/gate_readiness_page.dart';
import 'package:soundtitle/bridge/generated/gate.dart';
import 'package:soundtitle/bridge/generated/key_state.dart';
import 'package:soundtitle/pages/totp_page.dart' as totp_page;
import 'package:soundtitle/pages/totp_policy_page.dart';

void main() {
  test('TOTP page widget builds', () {
    expect(
      const totp_page.TotpPage(key: ValueKey("totp")),
      isA<totp_page.TotpPage>(),
    );
  });

  testWidgets('SoundTitle red key home renders its locked visual baseline', (
    tester,
  ) async {
    await tester.pumpWidget(const SoundTitleApp());
    expect(find.text('SoundTitle'), findsOneWidget);
    expect(find.text('未连接'), findsOneWidget);
    expect(find.text('Rust Core 未初始化'), findsOneWidget);
    expect(find.text('可信 Rust Core 尚未初始化；注册与 Gate 暂不开放'), findsOneWidget);
    expect(find.text('继续注册'), findsOneWidget);
    expect(find.text('审计链待验证'), findsOneWidget);
    expect(find.text('Core 已连接 · 安全功能受限'), findsNothing);
    final registrationButton = tester.widget<FilledButton>(
      find.ancestor(of: find.text('继续注册'), matching: find.byType(FilledButton)),
    );
    expect(registrationButton.onPressed, isNull);
  });

  testWidgets('Core ready still reports security setup incomplete', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: SoundTitleHomePage(
          isGreen: false,
          round: 0,
          coreReady: true,
          enrollmentAvailable: false,
          auditValid: true,
        ),
      ),
    );
    expect(find.text('红钥匙 · 受限'), findsOneWidget);
    expect(find.text('Rust Core 已连接'), findsOneWidget);
    expect(find.textContaining('钥匙状态与安全密钥恢复未接通'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('SQLite 审计链一致'),
      200,
      scrollable: find.byType(Scrollable),
    );
    expect(find.text('SQLite 审计链一致'), findsOneWidget);
    expect(find.textContaining('外部回滚锚点未接入'), findsOneWidget);
    expect(find.text('注册待安全密钥接入'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Core not ready keeps registration locked', (tester) async {
    await tester.pumpWidget(const SoundTitleApp());
    final registrationButton = tester.widget<FilledButton>(
      find.ancestor(of: find.text('继续注册'), matching: find.byType(FilledButton)),
    );
    expect(registrationButton.onPressed, isNull);
    expect(find.text('Rust Core 未初始化'), findsOneWidget);
  });

  testWidgets(
    'settings and history paths render without horizontal overflow at narrow width',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(const SoundTitleApp());
      await tester.tap(find.byTooltip('设置'));
      await tester.pumpAndSettle();
      expect(find.text('隐私与系统'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Gate page shows red and green key states', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: GatePage(keyState: KeyState.redDayOne)),
    );
    expect(find.text('红钥匙 · 限低风险 denoise'), findsOneWidget);
    expect(find.text('生产授权入口关闭'), findsOneWidget);
    await tester.pumpWidget(
      const MaterialApp(home: GatePage(keyState: KeyState.greenActive)),
    );
    expect(find.text('绿钥匙 · 可申请 Gate'), findsOneWidget);
    expect(find.text('生产授权入口关闭'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Gate readiness page shows unconnected state without authorizing',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: GateReadinessPage()));
      expect(find.text('只读 readiness'), findsOneWidget);
      expect(find.text('生产授权入口关闭'), findsOneWidget);
      expect(find.textContaining('readiness 为 false'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Gate readiness renders read-only values', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: GateReadinessPage(
          readiness: GateReadiness(
            transportReady: false,
            captureReady: false,
            activeChallenges: 0,
            activeTokens: 0,
            lowRiskDenoiseAllowed: true,
            greenOperationsAllowed: false,
          ),
        ),
      ),
    );
    expect(find.text('false'), findsWidgets);
    expect(find.text('0'), findsNWidgets(2));
    expect(find.text('true'), findsOneWidget);
    expect(find.text('生产授权入口关闭'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('key lifecycle buttons require confirmation', (tester) async {
    var suspended = false;
    await tester.pumpWidget(
      MaterialApp(
        home: SoundTitleHomePage(
          keyState: KeyState.redDayOne,
          round: 0,
          coreReady: true,
          enrollmentAvailable: false,
          auditValid: true,
          onSuspendKey: () async {
            suspended = true;
          },
        ),
      ),
    );
    await tester.tap(find.text('暂停钥匙'));
    await tester.pumpAndSettle();
    expect(find.text('确认暂停'), findsOneWidget);
    expect(suspended, isFalse);
    await tester.tap(find.text('确认暂停'));
    await tester.pumpAndSettle();
    expect(suspended, isTrue);
  });

  testWidgets('suspended and revoked keys render explicit non-red states', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: SoundTitleHomePage(
          keyState: KeyState.suspended,
          round: 3,
          coreReady: true,
          enrollmentAvailable: false,
          auditValid: true,
        ),
      ),
    );
    expect(find.text('已暂停'), findsOneWidget);
    expect(find.text('钥匙状态不可操作'), findsOneWidget);
    await tester.pumpWidget(
      const MaterialApp(
        home: SoundTitleHomePage(
          keyState: KeyState.revoked,
          round: 5,
          coreReady: true,
          enrollmentAvailable: false,
          auditValid: true,
        ),
      ),
    );
    expect(find.text('已吊销'), findsOneWidget);
    expect(find.text('钥匙状态不可操作'), findsOneWidget);
  });

  testWidgets('failed audit never reports consistency or enables enrollment', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: SoundTitleHomePage(
          isGreen: false,
          round: 0,
          coreReady: true,
          enrollmentAvailable: true,
        ),
      ),
    );
    expect(find.text('审计链校验失败'), findsOneWidget);
    expect(find.textContaining('一致'), findsNothing);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
  });

  testWidgets('audit page honestly shows not wired and fabricates no events', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: AuditPage()));
    expect(find.text('只读审计明细'), findsOneWidget);
    expect(find.text('审计明细接口未接入'), findsOneWidget);
    expect(find.textContaining('StBridge 尚未提供 getAuditTail'), findsOneWidget);
    expect(find.textContaining('evt_'), findsNothing);
    expect(find.textContaining('event_id:'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('接入后的展示字段'),
      200,
      scrollable: find.byType(Scrollable),
    );
    expect(find.text('接入后的展示字段'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings opens the read-only audit page at narrow width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        routes: {'/audit': (_) => const AuditPage()},
        home: const SettingsPage(),
      ),
    );
    await tester.scrollUntilVisible(
      find.text('SHA-256 审计链'),
      200,
      scrollable: find.byType(Scrollable),
    );
    await tester.tap(find.text('SHA-256 审计链'));
    await tester.pumpAndSettle();
    expect(find.text('审计明细接口未接入'), findsOneWidget);
    expect(find.byType(AuditPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('TOTP policy page reports 未接入 while the bridge is ungenerated', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: TotpPolicyPage()));
    expect(find.text('TOTP 策略'), findsNWidgets(2));
    expect(find.text('策略快照'), findsOneWidget);
    expect(find.text('未接入'), findsNWidgets(6));
    for (final field in const [
      'vault_open',
      'account_count',
      'red_key_requires_biometric',
      'green_key_requires_voiceprint',
      'production_authorization_enabled',
    ]) {
      expect(find.text(field), findsOneWidget);
    }
    expect(find.text('false'), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
    expect(find.byType(TextButton), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'TOTP policy page renders the read-only snapshot without toggles',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        const MaterialApp(
          home: TotpPolicyPage(
            snapshot: TotpPolicySnapshot(
              vaultOpen: true,
              accountCount: 2,
              redKeyRequiresBiometric: true,
              greenKeyRequiresVoiceprint: true,
            ),
          ),
        ),
      );
      expect(find.text('只读'), findsOneWidget);
      expect(find.text('未接入'), findsNothing);
      expect(find.text('true'), findsNWidgets(3));
      expect(find.text('false'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(find.text('production_authorization_enabled'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
      expect(find.byType(TextButton), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Gate readiness page shows Rust error and not-wired state without fake values',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: GateReadinessPage(
            loadReadiness: () async =>
                throw StateError('rust_core_uninitialized'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('未接入'), findsWidgets);
      expect(find.textContaining('rust_core_uninitialized'), findsOneWidget);
      expect(find.textContaining('只读 readiness，不授权'), findsOneWidget);
      expect(find.text('true'), findsNothing);
      expect(find.text('false'), findsNothing);
      expect(find.textContaining('已授权'), findsNothing);
      expect(find.textContaining('已通过'), findsNothing);
      expect(find.byType(FilledButton), findsNothing);
      expect(find.byType(ElevatedButton), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Gate readiness page loads live fields, shows unready reason, and fits narrow width',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: GateReadinessPage(
            loadReadiness: () async => const GateReadiness(
              transportReady: false,
              captureReady: true,
              activeChallenges: 2,
              activeTokens: 1,
              lowRiskDenoiseAllowed: true,
              greenOperationsAllowed: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('已读取'), findsOneWidget);
      expect(find.textContaining('只读 readiness，不授权'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      expect(find.text('true'), findsNWidgets(2));
      expect(find.text('false'), findsNWidgets(2));
      expect(find.textContaining('不能申请 Challenge'), findsOneWidget);
      expect(find.textContaining('transport_ready=false'), findsOneWidget);
      expect(find.textContaining('已授权'), findsNothing);
      expect(find.textContaining('已通过'), findsNothing);
      expect(find.byType(FilledButton), findsNothing);
      expect(find.byType(ElevatedButton), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
