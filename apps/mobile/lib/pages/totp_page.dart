import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../bridge/generated/error.dart' as rust;
import '../bridge/generated/totp_vault.dart';
import '../bridge/st_bridge.dart';
import '../design/soundtitle_tokens.dart';
import '../util/soundtitle_format.dart';

class TotpPage extends StatefulWidget {
  const TotpPage({super.key});

  @override
  State<TotpPage> createState() => _TotpPageState();
}

class _TotpPageState extends State<TotpPage> {
  Future<List<TotpAccountSummary>>? _accounts;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  void _refresh() {
    if (_loaded) return;
    _loaded = true;
    setState(() {
      _accounts = StBridge.totpListAccounts();
    });
  }

  Future<void> _refreshAccounts() async {
    setState(() {
      _loaded = true;
      _accounts = StBridge.totpListAccounts();
    });
  }

  Future<void> _removeAccount(TotpAccountSummary account) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除验证码'),
        content: Text('删除 ${account.issuer} / ${account.label}？此操作不可撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await StBridge.totpRemoveAccount(account.accountId);
      if (!mounted) return;
      await _refreshAccounts();
    } on rust.SoundTitleError catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error.message)));
    }
  }

  Future<void> _addAccount() async {
    final uri = await showDialog<String>(
      context: context,
      builder: (context) => const _AddTotpDialog(),
    );
    if (!mounted || uri == null || uri.trim().isEmpty) return;
    try {
      await StBridge.totpImportAccount(uri.trim());
      if (!mounted) return;
      setState(() {
        _accounts = StBridge.totpListAccounts();
      });
    } on rust.SoundTitleError catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error.message)));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('验证码', style: StType.title),
      actions: [
        IconButton(
          tooltip: 'TOTP 策略',
          onPressed: () => Navigator.of(context).pushNamed('/totp-policy'),
          icon: const Icon(Icons.verified_user_outlined),
        ),
      ],
    ),
    body: FutureBuilder<List<TotpAccountSummary>>(
      future: _accounts,
      builder: (context, snapshot) {
        if (snapshot.hasError) return const _VaultUnavailable();
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final accounts = snapshot.data!;
        return ListView(
          padding: const EdgeInsets.all(StSpace.lg),
          children: [
            Text('验证码', style: StType.display),
            const SizedBox(height: StSpace.sm),
            Text(
              '密钥加密保存在本机；原始验证码不写入审计日志。',
              style: StType.body.copyWith(color: StColors.mutedForeground),
            ),
            const SizedBox(height: StSpace.lg),
            if (accounts.isEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(StSpace.md),
                  child: Text(
                    '还没有绑定验证码。添加网站的 otpauth:// 绑定链接。',
                    style: StType.body.copyWith(
                      color: StColors.mutedForeground,
                    ),
                  ),
                ),
              ),
            for (final account in accounts) ...[
              _TotpAccountTile(
                account: account,
                onRemove: () => _removeAccount(account),
              ),
              const SizedBox(height: StSpace.md),
            ],
            const SizedBox(height: StSpace.md),
            FilledButton.icon(
              onPressed: _addAccount,
              icon: const Icon(Icons.add_rounded),
              label: const Text('添加验证码'),
            ),
            const SizedBox(height: StSpace.sm),
            Text(
              '扫码绑定尚未接入；可先粘贴网站提供的 otpauth:// 链接。',
              style: StType.caption.copyWith(color: StColors.mutedForeground),
            ),
          ],
        );
      },
    ),
  );
}

class _TotpAccountTile extends StatelessWidget {
  const _TotpAccountTile({required this.account, required this.onRemove});

  final TotpAccountSummary account;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) => Card(
    child: ListTile(
      leading: const Icon(Icons.pin_outlined, color: StColors.accent),
      title: Text(account.issuer, style: StType.label),
      subtitle: Text(
        '${account.label} · ${account.digits} 位 · ${account.algorithm}',
        style: StType.caption.copyWith(color: StColors.mutedForeground),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: '删除验证码',
            onPressed: onRemove,
            icon: const Icon(Icons.delete_outline_rounded),
          ),
          const Icon(Icons.chevron_right_rounded),
        ],
      ),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => TotpReadPage(account: account)),
      ),
    ),
  );
}

class _AddTotpDialog extends StatefulWidget {
  const _AddTotpDialog();

  @override
  State<_AddTotpDialog> createState() => _AddTotpDialogState();
}

class _AddTotpDialogState extends State<_AddTotpDialog> {
  final _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('添加验证码'),
    content: TextField(
      controller: _controller,
      autofocus: true,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: TextInputType.url,
      maxLines: 4,
      minLines: 2,
      decoration: InputDecoration(
        hintText: 'otpauth://totp/...',
        errorText: _error,
        border: const OutlineInputBorder(),
      ),
      onChanged: (_) {
        if (_error != null) setState(() => _error = null);
      },
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () {
          if (_controller.text.trim().isEmpty) {
            setState(() => _error = '请输入 otpauth:// 绑定链接');
            return;
          }
          Navigator.of(context).pop(_controller.text);
        },
        child: const Text('保存'),
      ),
    ],
  );
}

class TotpReadPage extends StatefulWidget {
  const TotpReadPage({super.key, required this.account});

  final TotpAccountSummary account;

  @override
  State<TotpReadPage> createState() => _TotpReadPageState();
}

class _TotpReadPageState extends State<TotpReadPage> {
  TotpCode? _code;
  String? _error;
  int _matched = 0;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadCode();
  }

  Future<void> _loadCode() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final code = await StBridge.totpShowCode(widget.account.accountId);
      if (!mounted) return;
      setState(() {
        _code = code;
        _matched = 0;
        _error = null;
      });
    } on rust.SoundTitleError catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _hear(int digit) async {
    if (_code == null || _busy) return;
    setState(() => _busy = true);
    try {
      final result = await StBridge.totpHearDigit(
        widget.account.accountId,
        digit,
      );
      if (!mounted) return;
      switch (result.status) {
        case 'matched':
          setState(() {
            _matched = result.matched;
            _error = null;
          });
        case 'complete':
          setState(() {
            _matched = _code!.code.length;
            _error = null;
          });
        case 'mismatch':
          setState(() {
            _matched = 0;
            _error = totpHearMessage('mismatch');
          });
        case 'expired':
          setState(() {
            _matched = 0;
            _error = totpHearMessage('expired');
          });
          await _loadCode();
        default:
          setState(() => _error = totpHearMessage('unknown'));
      }
    } on rust.SoundTitleError catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _renew() async {
    if (_busy) return;
    await _loadCode();
  }

  @override
  Widget build(BuildContext context) {
    final code = _code;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.account.issuer, style: StType.title),
        actions: [
          IconButton(
            tooltip: '刷新验证码',
            onPressed: _busy ? null : _renew,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(StSpace.lg),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(StSpace.lg),
              child: Column(
                children: [
                  Text(
                    code?.code ?? '—',
                    style: StType.display.copyWith(
                      fontFamily: 'RobotoMono',
                      letterSpacing: 6,
                    ),
                    semanticsLabel: '当前验证码',
                  ),
                  const SizedBox(height: StSpace.md),
                  Text(
                    code == null
                        ? '正在读取验证码'
                        : '剩余 ${totpRemainingSeconds(code.remainingMs)} 秒',
                    style: StType.caption.copyWith(
                      color: StColors.mutedForeground,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: StSpace.md),
          Text(
            '读码核对',
            style: StType.label.copyWith(color: StColors.mutedForeground),
          ),
          const SizedBox(height: StSpace.sm),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (var index = 0; index < (code?.code.length ?? 0); index++)
                Container(
                  width: 40,
                  height: 48,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(StRadius.sm),
                    border: Border.all(
                      color: index < _matched
                          ? StColors.greenKey
                          : StColors.divider,
                    ),
                  ),
                  child: Text(
                    index < _matched ? code!.code[index] : '·',
                    style: StType.title.copyWith(
                      fontFamily: 'RobotoMono',
                      color: index < _matched
                          ? StColors.greenKey
                          : StColors.mutedForeground,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: StSpace.sm),
          Text(
            _error ?? '用键盘逐位输入刚才读出的数字，核验不发送到网络。',
            style: StType.caption.copyWith(
              color: _error == null
                  ? StColors.mutedForeground
                  : StColors.warning,
            ),
          ),
          const SizedBox(height: StSpace.md),
          for (var row = 0; row < 3; row++) ...[
            Row(
              children: [
                for (var offset = 1; offset <= 3; offset++)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(StSpace.xs),
                      child: OutlinedButton(
                        onPressed: code == null || _busy
                            ? null
                            : () => _hear(row * 3 + offset),
                        child: Text('${row * 3 + offset}'),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: StSpace.sm),
          ],
        ],
      ),
    );
  }
}

class _VaultUnavailable extends StatelessWidget {
  const _VaultUnavailable();

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(StSpace.lg),
      child: Text(
        '验证码仓库尚未打开。请先完成设备密钥初始化。',
        style: StType.body.copyWith(color: StColors.mutedForeground),
        textAlign: TextAlign.center,
      ),
    ),
  );
}
