import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/bridge/generated/audit.dart';
import 'package:soundtitle/bridge/generated/error.dart';
import 'package:soundtitle/bridge/generated/key_state.dart';
import 'package:soundtitle/pages/audit_page.dart';
import 'package:soundtitle/pages/gate_readiness_page.dart';
import 'package:soundtitle/pages/home_page.dart';
import 'package:soundtitle/pages/post_process_page.dart';
import 'package:soundtitle/pages/recordings_page.dart';
import 'package:soundtitle/pages/totp_page.dart';

/// Pure structural widget snapshots for the key pages.
///
/// They never load the Rust library or compare golden images. Pages are driven
/// only through constructor parameters that existing widget tests already use.
void main() {
  testWidgets('HomePage red key snapshot stays actionable and consistent', (
    tester,
  ) async {
    _useNarrowSurface(tester);
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(
      MaterialApp(
        home: SoundTitleHomePage(
          keyState: KeyState.redDayOne,
          round: 2,
          coreReady: true,
          enrollmentAvailable: true,
          auditValid: true,
          onSuspendKey: () async {},
          onRevokeKey: () async {},
        ),
      ),
    );

    expect(find.text('SoundTitle'), findsOneWidget);
    expect(find.text('声纹语义锁'), findsOneWidget);
    expect(find.text('红钥匙 · 受限'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('红钥匙 · 受限钥匙状态')), findsOneWidget);
    expect(find.text('Rust Core 已连接'), findsOneWidget);
    expect(find.text('审计记录已持久化；钥匙状态与安全密钥恢复未接通，注册与授权仍关闭'), findsOneWidget);
    expect(find.text('继续注册'), findsOneWidget);
    expect(_filledButton(tester, '继续注册').onPressed, isNotNull);
    expect(find.text('注册进度 2 / 5'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('注册进度 2 / 5 40%')), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.4,
    );
    expect(_outlinedButton(tester, '暂停钥匙').onPressed, isNotNull);
    expect(_outlinedButton(tester, '吊销钥匙').onPressed, isNotNull);
    expect(find.text('监听关闭'), findsOneWidget);
    expect(find.text('后期队列'), findsOneWidget);
    semantics.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets('HomePage green key snapshot stays actionable and ready', (
    tester,
  ) async {
    _useNarrowSurface(tester);
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(
      MaterialApp(
        home: SoundTitleHomePage(
          keyState: KeyState.greenActive,
          isGreen: true,
          round: 5,
          coreReady: true,
          enrollmentAvailable: true,
          auditValid: true,
          onSuspendKey: () async {},
          onRevokeKey: () async {},
        ),
      ),
    );

    expect(find.text('绿钥匙'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('绿钥匙钥匙状态')), findsOneWidget);
    expect(find.text('绿钥匙策略已就绪'), findsOneWidget);
    expect(find.text('高风险操作仍需真实采集与可信 Gate 令牌'), findsOneWidget);
    expect(find.text('测试 Gate'), findsOneWidget);
    expect(_filledButton(tester, '测试 Gate').onPressed, isNotNull);
    expect(find.text('注册完成'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('注册完成 100%')), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      1.0,
    );
    expect(_outlinedButton(tester, '暂停钥匙').onPressed, isNotNull);
    expect(_outlinedButton(tester, '吊销钥匙').onPressed, isNotNull);
    expect(find.text('继续注册'), findsNothing);
    expect(find.text('Rust Core 未初始化'), findsNothing);
    semantics.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets('HomePage suspended key snapshot disables action with reason', (
    tester,
  ) async {
    _useNarrowSurface(tester);
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(
      MaterialApp(
        home: SoundTitleHomePage(
          keyState: KeyState.suspended,
          round: 3,
          coreReady: true,
          enrollmentAvailable: true,
          auditValid: true,
        ),
      ),
    );

    expect(find.text('已暂停'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('已暂停钥匙状态')), findsOneWidget);
    expect(find.text('当前钥匙不可授权'), findsOneWidget);
    expect(find.text('钥匙已暂停或吊销，授权入口保持关闭'), findsOneWidget);
    expect(find.text('继续注册'), findsOneWidget);
    expect(_filledButton(tester, '继续注册').onPressed, isNull);
    expect(find.text('钥匙状态不可操作'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('钥匙状态不可操作 0%')), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.0,
    );
    expect(find.text('暂停钥匙'), findsNothing);
    expect(find.text('吊销钥匙'), findsNothing);
    semantics.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets('HomePage revoked key snapshot disables action with reason', (
    tester,
  ) async {
    _useNarrowSurface(tester);
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(
      MaterialApp(
        home: SoundTitleHomePage(
          keyState: KeyState.revoked,
          round: 5,
          coreReady: true,
          enrollmentAvailable: true,
          auditValid: true,
        ),
      ),
    );

    expect(find.text('已吊销'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('已吊销钥匙状态')), findsOneWidget);
    expect(find.text('当前钥匙不可授权'), findsOneWidget);
    expect(find.text('钥匙已暂停或吊销，授权入口保持关闭'), findsOneWidget);
    expect(find.text('继续注册'), findsOneWidget);
    expect(_filledButton(tester, '继续注册').onPressed, isNull);
    expect(find.text('钥匙状态不可操作'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('钥匙状态不可操作 0%')), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.0,
    );
    expect(find.text('暂停钥匙'), findsNothing);
    expect(find.text('吊销钥匙'), findsNothing);
    semantics.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets('TotpPage shows unconnected vault state without FFI', (
    tester,
  ) async {
    // TotpPage used to call StBridge.totpListAccounts() synchronously in
    // initState, and generated FRB threw before FutureBuilder could show its
    // unconnected body. The call now runs through Future.sync, so a missing
    // Rust core (for example on the web, where the wasm module is not
    // available) renders the honest vault-not-open body instead of crashing.
    await tester.pumpWidget(const MaterialApp(home: TotpPage()));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('验证码仓库尚未打开。请先完成设备密钥初始化。'), findsOneWidget);
  });

  testWidgets('AuditPage empty snapshot shows real empty hint and export', (
    tester,
  ) async {
    _useNarrowSurface(tester);
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(
      MaterialApp(
        home: AuditPage(
          loadEvents: ({int limit = 50, String? cursor}) async =>
              const <AuditEvent>[],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('审计明细'), findsOneWidget);
    expect(find.text('只读审计明细'), findsOneWidget);
    expect(find.textContaining('只读，不写事件'), findsOneWidget);
    expect(find.text('外部回滚锚点未接入'), findsOneWidget);
    expect(find.text('只读导出'), findsOneWidget);
    expect(find.textContaining('从 Rust Core 读取完整审计链'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('导出 JSONL')), findsOneWidget);
    final exportButton = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey('audit-export-jsonl')),
    );
    expect(exportButton.onPressed, isNotNull);
    expect(find.text('暂无审计事件'), findsOneWidget);
    expect(find.text('SQLite 审计链中还没有记录；事件出现后会按真实数据列出。'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);
    expect(find.textContaining('evt_'), findsNothing);
    expect(find.text('审计明细加载失败'), findsNothing);
    semantics.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets('AuditPage error snapshot surfaces Rust message and retry', (
    tester,
  ) async {
    _useNarrowSurface(tester);
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(
      MaterialApp(
        home: AuditPage(
          loadEvents: ({int limit = 50, String? cursor}) async {
            throw const SoundTitleError(
              code: SoundTitleErrorCode.auditChainInvalid,
              message: 'audit chain verification failed',
              retryable: false,
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('审计明细'), findsOneWidget);
    expect(find.text('只读审计明细'), findsOneWidget);
    expect(find.textContaining('只读，不写事件'), findsOneWidget);
    expect(find.text('外部回滚锚点未接入'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('导出 JSONL')), findsOneWidget);
    final exportButton = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey('audit-export-jsonl')),
    );
    expect(exportButton.onPressed, isNotNull);
    expect(find.text('审计明细加载失败'), findsOneWidget);
    expect(find.text('audit chain verification failed'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(_outlinedButton(tester, '重试').onPressed, isNotNull);
    expect(find.text('暂无审计事件'), findsNothing);
    expect(find.text('加载更多'), findsNothing);
    expect(find.textContaining('evt_'), findsNothing);
    expect(find.textContaining('一致'), findsNothing);
    semantics.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets('GateReadinessPage unconnected snapshot stays read-only', (
    tester,
  ) async {
    _useNarrowSurface(tester);

    await tester.pumpWidget(const MaterialApp(home: GateReadinessPage()));

    expect(find.text('Gate 就绪状态'), findsNWidgets(2));
    expect(
      find.text('只读 readiness，不授权；授权仍需要 Gate challenge、可信声纹和语义核验。'),
      findsOneWidget,
    );
    expect(find.text('只读 readiness'), findsOneWidget);
    expect(find.text('未接入'), findsNWidgets(7));
    expect(find.text('MCP / IPC 通道'), findsOneWidget);
    expect(find.text('可信音频采集'), findsOneWidget);
    expect(find.text('待验证 Challenge'), findsOneWidget);
    expect(find.text('活动 Token'), findsOneWidget);
    expect(find.text('低风险 denoise'), findsOneWidget);
    expect(find.text('绿钥匙操作'), findsOneWidget);
    expect(find.text('生产授权入口关闭'), findsOneWidget);
    expect(
      find.text('readiness 为 false 或未接入时，不能申请 Challenge。'),
      findsOneWidget,
    );
    expect(find.byType(FilledButton), findsNothing);
    expect(find.byType(OutlinedButton), findsNothing);
    expect(find.byType(TextButton), findsNothing);
    expect(find.byType(Switch), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'RecordingsPage honestly shows unconnected queue on narrow screen',
    (tester) async {
      _useNarrowSurface(tester);

      await tester.pumpWidget(const MaterialApp(home: RecordingsPage()));

      expect(find.text('录音队列'), findsOneWidget);
      expect(find.text('队列未接入'), findsOneWidget);
      expect(find.textContaining('StorageAdapter 未接线'), findsOneWidget);
      expect(find.text('当前队列为空'), findsNothing);
      expect(find.textContaining('已上传'), findsNothing);
      expect(find.textContaining('已授权'), findsNothing);
      expect(find.text('开始主动录音'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('PostProcessPage stays unconnected without success copy', (
    tester,
  ) async {
    _useNarrowSurface(tester);

    await tester.pumpWidget(const MaterialApp(home: PostProcessPage()));

    expect(find.text('后期处理'), findsOneWidget);
    expect(find.text('RX / True Spectral 未接线；不发送任务'), findsOneWidget);
    expect(find.textContaining('只读状态未接入'), findsOneWidget);
    expect(find.text('RX 降噪'), findsOneWidget);
    expect(find.text('RX 人声分离'), findsOneWidget);
    expect(find.text('True Spectral'), findsOneWidget);
    expect(find.textContaining('成功'), findsNothing);
    expect(find.textContaining('已完成'), findsNothing);
    expect(find.textContaining('已授权'), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

void _useNarrowSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

FilledButton _filledButton(WidgetTester tester, String label) =>
    tester.widget<FilledButton>(
      find.ancestor(of: find.text(label), matching: find.byType(FilledButton)),
    );

OutlinedButton _outlinedButton(WidgetTester tester, String label) =>
    tester.widget<OutlinedButton>(
      find.ancestor(
        of: find.text(label),
        matching: find.byType(OutlinedButton),
      ),
    );
