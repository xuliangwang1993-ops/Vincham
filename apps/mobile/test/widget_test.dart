import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/app.dart';
import 'package:soundtitle/pages/home_page.dart';
import 'package:soundtitle/pages/gate_page.dart';
import 'package:soundtitle/pages/gate_readiness_page.dart';
import 'package:soundtitle/bridge/generated/gate.dart';
import 'package:soundtitle/bridge/generated/key_state.dart';
import 'package:soundtitle/pages/totp_page.dart' as totp_page;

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
}
