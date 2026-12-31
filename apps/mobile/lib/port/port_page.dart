import 'package:material_ui/material_ui.dart';

import '../bridge/generated/totp_vault.dart';
import '../bridge/st_bridge.dart';
import '../components/st_buttons.dart';
import '../components/st_card.dart';
import '../components/st_passcode.dart';
import '../components/st_status_row.dart';
import '../design/soundtitle_tokens.dart';
import '../gate_lock/port_session_login_panel.dart';
import '../pages/totp_page.dart';
import '../port/port_session_store.dart';
import '../util/platform_int.dart';

/// Port tab: code reading plus Port login only.
///
/// TOTP accounts and read-code, otpauth paste, account login / 2FA, unified
/// 2FA verification (/port/verify), import / OCR (/port/import) and the Port
/// session login. The mic strip and MCP connections moved to the Gate tab.
class PortPage extends StatefulWidget {
  const PortPage({
    super.key,
    this.totpAccountsLoader,
    this.portSession,
    this.totpCodeLoader,
  });

  /// Optional override for tests; defaults to [StBridge.totpListAccounts].
  final Future<List<TotpAccountSummary>> Function()? totpAccountsLoader;

  /// Optional Port session store override for tests.
  final PortSessionStore? portSession;

  /// Optional override for tests; defaults to [StBridge.totpShowCode].
  final Future<TotpCode> Function(String accountId)? totpCodeLoader;

  @override
  State<PortPage> createState() => _PortPageState();
}

class _PortPageState extends State<PortPage> {
  late Future<List<TotpAccountSummary>> _accounts;
  Future<TotpCode?>? _codeFuture;

  @override
  void initState() {
    super.initState();
    _accounts = _loadAccounts();
    _codeFuture = _loadCode();
  }

  Future<TotpCode?> _loadCode() async {
    try {
      final accounts = await _accounts;
      if (accounts.isEmpty) return null;
      final first = accounts.first;
      final loader = widget.totpCodeLoader ?? StBridge.totpShowCode;
      return await Future<TotpCode?>.sync(() => loader(first.accountId));
    } on Object {
      return null;
    }
  }

  Future<List<TotpAccountSummary>> _loadAccounts() async {
    final loader = widget.totpAccountsLoader ?? StBridge.totpListAccounts;
    try {
      return await loader();
    } on Object {
      return const <TotpAccountSummary>[];
    }
  }

  void _reload() {
    setState(() {
      _accounts = _loadAccounts();
      _codeFuture = _loadCode();
    });
  }

  Future<void> _openTotpManager() async {
    await Navigator.of(context).pushNamed('/totp');
    if (mounted) _reload();
  }

  Future<void> _openAccount() async {
    await Navigator.of(context).pushNamed('/account');
  }

  Future<void> _openReadPage(TotpAccountSummary account) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => TotpReadPage(account: account)),
    );
    if (mounted) _reload();
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(StSpace.page, 10, StSpace.page, 28),
    children: [
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Port', style: StType.display),
                SizedBox(height: 6),
                Text(
                  'Authentication and authorization management',
                  style: StType.subtitle,
                ),
              ],
            ),
          ),
          Container(
            width: 36,
            height: 36,
            margin: const EdgeInsets.only(top: 4),
            decoration: BoxDecoration(
              color: StColors.chipSurface,
              borderRadius: BorderRadius.circular(StRadius.md),
            ),
            child: const Icon(
              Icons.notifications_none_outlined,
              size: 18,
              color: StColors.mutedForeground,
            ),
          ),
        ],
      ),
      const SizedBox(height: 18),
      FutureBuilder<TotpCode?>(
        future: _codeFuture ?? Future<TotpCode?>.value(null),
        builder: (context, snapshot) {
          final code = snapshot.data;
          final remainingMs =
              code == null ? 0 : platformInt64ToInt(code.remainingMs);
          final total = 30000.0;
          final progress = (remainingMs / total).clamp(0.0, 1.0);
          return StCard(
            child: StPasscode(
              code: code?.code ?? '—',
              progress: progress,
              footerLeft: code == null
                  ? '等待读取一次性口令'
                  : '剩余 ${(remainingMs / 1000).ceil()} 秒',
              footerRight: '点击复制',
              onTap: () => _openTotpManager(),
            ),
          );
        },
      ),
      const SizedBox(height: StSpace.gap),
      StCard(
        padding: EdgeInsets.zero,
        child: Column(
          children: [
            StStatusRow(
              icon: Icons.public_outlined,
              title: 'Browser',
              subtitle: '已连接 · soundtitle.org',
              trailingPill: const StStatusPill(
                label: 'Connected',
                dotColor: StColors.ok,
              ),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: StSpace.cardPad),
              child: Divider(height: 1, color: StColors.line),
            ),
            StStatusRow(
              icon: Icons.mail_outline,
              title: 'Email',
              subtitle: '等待授权确认',
              trailingPill: const StStatusPill(
                label: 'Pending',
                dotColor: StColors.warning,
              ),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: StSpace.cardPad),
              child: Divider(height: 1, color: StColors.line),
            ),
            StStatusRow(
              icon: Icons.verified_user_outlined,
              title: 'Authenticator',
              subtitle: '已连接',
              trailingPill: const StStatusPill(
                label: 'Connected',
                dotColor: StColors.ok,
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: StSpace.gap),
      StPrimaryButton(
        label: 'Sign in with soundtitle.org',
        onPressed: _openAccount,
      ),
      const SizedBox(height: StSpace.gap),
      FutureBuilder<List<TotpAccountSummary>>(
        future: _accounts,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return StCard(
              child: const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              ),
            );
          }
          final accounts = snapshot.hasError
              ? const <TotpAccountSummary>[]
              : snapshot.data ?? const <TotpAccountSummary>[];
          if (accounts.isEmpty) {
            return StCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('授权状态', style: StType.groupLabel),
                  const SizedBox(height: 12),
                  const Text('验证码仓库尚未打开', style: StType.rowTitle),
                  const SizedBox(height: 6),
                  const Text(
                    '可先粘贴网站提供的 otpauth:// 链接，打开或添加验证码账号。',
                    style: StType.subtitle,
                  ),
                  const SizedBox(height: 14),
                  StSecondaryButton(
                    label: '粘贴 otpauth:// 链接',
                    icon: Icons.link,
                    onPressed: _openTotpManager,
                  ),
                ],
              ),
            );
          }
          return StCard(
            padding: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(
                    StSpace.cardPad,
                    14,
                    StSpace.cardPad,
                    6,
                  ),
                  child: Text('TOTP 账号', style: StType.groupLabel),
                ),
                for (var i = 0; i < accounts.length; i++) ...[
                  if (i > 0)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: StSpace.cardPad),
                      child: Divider(height: 1, color: StColors.line),
                    ),
                  StStatusRow(
                    icon: Icons.pin_outlined,
                    title: accounts[i].issuer.isEmpty
                        ? accounts[i].label
                        : '${accounts[i].issuer} · ${accounts[i].label}',
                    subtitle:
                        '${accounts[i].algorithm} · ${accounts[i].digits} 位 · '
                        '${platformInt64ToInt(accounts[i].periodMs) ~/ 1000} 秒',
                    onTap: () => _openReadPage(accounts[i]),
                  ),
                ],
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    StSpace.cardPad,
                    4,
                    StSpace.cardPad,
                    12,
                  ),
                  child: GestureDetector(
                    onTap: _openTotpManager,
                    behavior: HitTestBehavior.opaque,
                    child: Row(
                      children: [
                        const Icon(
                          Icons.link_rounded,
                          size: 18,
                          color: StColors.accentText,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '粘贴 otpauth:// 链接',
                          style: StType.label.copyWith(
                            color: StColors.accentText,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
      const SizedBox(height: StSpace.gap),
      StCard(
        padding: EdgeInsets.zero,
        child: Column(
          children: [
            StStatusRow(
              icon: Icons.login_rounded,
              title: '登录 / 二次认证',
              subtitle: '打开 SoundTitle 账号登录与二次认证',
              onTap: _openAccount,
            ),
          ],
        ),
      ),
      const SizedBox(height: StSpace.gap),
      StCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('2FA 统一核验与导入', style: StType.rowTitle),
            const SizedBox(height: 6),
            const Text(
              '支持短信快捷指令拉起、Google 验证器批量导入、截图/相机 OCR、邮件码与一次性链接。',
              style: StType.caption,
            ),
            const SizedBox(height: 14),
            StSecondaryButton(
              label: '统一 2FA 核验',
              icon: Icons.verified_user_outlined,
              onPressed: () => Navigator.of(context).pushNamed('/port/verify'),
            ),
            const SizedBox(height: 10),
            StSecondaryButton(
              label: '扫码 / 截图导入 & OCR',
              icon: Icons.qr_code_scanner_rounded,
              onPressed: () async {
                await Navigator.of(context).pushNamed('/port/import');
                if (mounted) _reload();
              },
            ),
          ],
        ),
      ),
      const SizedBox(height: StSpace.gap),
      StCard(
        key: const ValueKey('port-login-section'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Port 登录', style: StType.rowTitle),
            const SizedBox(height: 6),
            const Text(
              '登录 Port 后端会话：Gate 声音锁用它核对声纹，Windows 用它识别口令。',
              style: StType.caption,
            ),
            const SizedBox(height: 10),
            PortSessionLoginPanel(session: widget.portSession),
          ],
        ),
      ),
      const SizedBox(height: StSpace.gap),
      const StCard(
        padding: EdgeInsets.zero,
        child: StStatusRow(
          icon: Icons.key_outlined,
          title: 'Key Safe',
          subtitle: '密钥保险库 · 尚未配置',
        ),
      ),
    ],
  );
}
