import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/bridge/generated/audit.dart';
import 'package:soundtitle/bridge/generated/error.dart';
import 'package:soundtitle/pages/audit_page.dart';
import 'package:soundtitle/pages/gate_readiness_page.dart';
import 'package:soundtitle/pages/totp_page.dart';

/// Pure structural widget snapshots for the kept pages.
///
/// They never load the Rust library or compare golden images. Pages are driven
/// only through constructor parameters that existing widget tests already use.
void main() {
  testWidgets('TotpPage shows unconnected vault state without FFI', (
    tester,
  ) async {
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
}

void _useNarrowSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

OutlinedButton _outlinedButton(WidgetTester tester, String label) =>
    tester.widget<OutlinedButton>(
      find.ancestor(
        of: find.text(label),
        matching: find.byType(OutlinedButton),
      ),
    );
