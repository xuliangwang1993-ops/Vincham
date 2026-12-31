import 'package:material_ui/material_ui.dart';

import '../bridge/generated/totp_vault.dart';
import '../bridge/st_bridge.dart';
import '../design/soundtitle_tokens.dart';
import '../gate_lock/port_session_login_panel.dart';
import '../pages/totp_page.dart';
import '../port/port_otp_inbox_card.dart';
import '../port/port_session_store.dart';
import '../util/platform_int.dart';

/// Port tab: code reading plus Port login only.
///
/// TOTP accounts and read-code, otpauth paste, account login / 2FA, unified
/// 2FA verification (/port/verify), import / OCR (/port/import) and the Port
/// session login. The mic strip and MCP connections moved to the Gate tab.
class PortPage extends StatefulWidget {
  const PortPage({super.key, this.totpAccountsLoader, this.portSession});

  /// Optional override for tests; defaults to [StBridge.totpListAccounts].
  final Future<List<TotpAccountSummary>> Function()? totpAccountsLoader;

  /// Optional Port session store override for tests.
  final PortSessionStore? portSession;

  @override
  State<PortPage> createState() => _PortPageState();
}

class _PortPageState extends State<PortPage> {
  late Future<List<TotpAccountSummary>> _accounts;

  @override
  void initState() {
    super.initState();
    _accounts = _loadAccounts();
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
    padding: const EdgeInsets.all(StSpace.md),
    children: [
      Text('Port', style: StType.display),
      const SizedBox(height: StSpace.sm),
      Text('TOTP 验证码读码 + 账号登录', style: StType.caption),
      const SizedBox(height: StSpace.md),
      PortOtpInboxCard(session: widget.portSession),
      FutureBuilder<List<TotpAccountSummary>>(
        future: _accounts,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Card(
              child: Padding(
                padding: EdgeInsets.all(StSpace.md),
                child: Center(child: CircularProgressIndicator()),
              ),
            );
          }
          final accounts = snapshot.hasError
              ? const <TotpAccountSummary>[]
              : snapshot.data ?? const <TotpAccountSummary>[];
          if (accounts.isEmpty) {
            return Card(
              child: Padding(
                padding: const EdgeInsets.all(StSpace.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('验证码仓库尚未打开', style: StType.title),
                    const SizedBox(height: StSpace.sm),
                    Text(
                      '可先粘贴网站提供的 otpauth:// 链接，打开或添加验证码账号。',
                      style: StType.body,
                    ),
                    const SizedBox(height: StSpace.md),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: _openTotpManager,
                        icon: const Icon(Icons.link_rounded),
                        label: const Text('粘贴 otpauth:// 链接'),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(StSpace.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('TOTP 账号', style: StType.title),
                  const SizedBox(height: StSpace.sm),
                  for (final account in accounts)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(
                        Icons.pin_outlined,
                        color: StColors.accent,
                      ),
                      title: Text(
                        account.issuer.isEmpty
                            ? account.label
                            : '${account.issuer} · ${account.label}',
                      ),
                      subtitle: Text(
                        '${account.algorithm} · ${account.digits} 位 · ${platformInt64ToInt(account.periodMs) ~/ 1000} 秒',
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => _openReadPage(account),
                    ),
                  const SizedBox(height: StSpace.sm),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _openTotpManager,
                      icon: const Icon(Icons.link_rounded),
                      label: const Text('粘贴 otpauth:// 链接'),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
      const SizedBox(height: StSpace.md),
      Card(
        child: ListTile(
          leading: const Icon(Icons.login_rounded, color: StColors.accent),
          title: const Text('登录 / 二次认证'),
          subtitle: const Text('打开 SoundTitle 账号登录与二次认证'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: _openAccount,
        ),
      ),
      const SizedBox(height: StSpace.md),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(StSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('2FA 统一核验与导入', style: StType.title),
              const SizedBox(height: StSpace.xs),
              Text(
                '支持短信快捷指令拉起、Google 验证器批量导入、截图/相机 OCR、邮件码与一次性链接。',
                style: StType.caption,
              ),
              const SizedBox(height: StSpace.sm),
              Wrap(
                spacing: StSpace.sm,
                runSpacing: StSpace.sm,
                children: [
                  FilledButton.icon(
                    onPressed: () =>
                        Navigator.of(context).pushNamed('/port/verify'),
                    icon: const Icon(Icons.verified_user_outlined),
                    label: const Text('统一 2FA 核验'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await Navigator.of(context).pushNamed('/port/import');
                      if (mounted) _reload();
                    },
                    icon: const Icon(Icons.qr_code_scanner_rounded),
                    label: const Text('扫码 / 截图导入 & OCR'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: StSpace.md),
      Card(
        key: const ValueKey('port-login-section'),
        child: Padding(
          padding: const EdgeInsets.all(StSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Port 登录', style: StType.title),
              const SizedBox(height: StSpace.xs),
              Text(
                '登录 Port 后端会话：Gate 声音锁用它核对声纹，Windows 用它识别口令。',
                style: StType.caption,
              ),
              const SizedBox(height: StSpace.sm),
              PortSessionLoginPanel(session: widget.portSession),
            ],
          ),
        ),
      ),
      const SizedBox(height: StSpace.md),
      const Card(
        child: ListTile(
          leading: Icon(Icons.key_outlined),
          title: Text('Key Safe'),
          subtitle: Text('密钥保险库 · 尚未配置'),
        ),
      ),
    ],
  );
}
