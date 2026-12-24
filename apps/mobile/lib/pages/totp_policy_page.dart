import 'package:material_ui/material_ui.dart';

import '../bridge/generated/error.dart' as rust;
import '../bridge/generated/totp_vault.dart';
import '../bridge/st_bridge.dart';
import '../design/soundtitle_tokens.dart';

/// Read-only TOTP policy page backed by the real Rust core status.
///
/// It only renders [TotpPolicyStatus] and never opens the vault, mutates policy
/// or grants authorization. On load failure every value is shown as `未接入`
/// together with the Rust error message; no fallback value is invented.
class TotpPolicyPage extends StatefulWidget {
  const TotpPolicyPage({super.key, this.loadStatus});

  /// Optional override for tests; defaults to [StBridge.getTotpPolicyStatus].
  final Future<TotpPolicyStatus> Function()? loadStatus;

  @override
  State<TotpPolicyPage> createState() => _TotpPolicyPageState();
}

class _TotpPolicyPageState extends State<TotpPolicyPage> {
  late Future<TotpPolicyStatus> _status;

  @override
  void initState() {
    super.initState();
    _status = _load();
  }

  @override
  void didUpdateWidget(covariant TotpPolicyPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.loadStatus != widget.loadStatus) {
      _status = _load();
    }
  }

  Future<TotpPolicyStatus> _load() {
    final loader = widget.loadStatus ?? StBridge.getTotpPolicyStatus;
    try {
      return loader();
    } on Object catch (error) {
      return Future<TotpPolicyStatus>.error(error);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('TOTP 策略', style: StType.title)),
    body: FutureBuilder<TotpPolicyStatus>(
      future: _status,
      builder: (context, snapshot) {
        final loading = snapshot.connectionState != ConnectionState.done;
        final status = loading ? null : snapshot.data;
        final error = loading ? null : snapshot.error;
        final failed = !loading && status == null;
        final badge = loading
            ? '加载中'
            : status != null
            ? '只读'
            : '未接入';
        final badgeColor = loading
            ? StColors.mutedForeground
            : status != null
            ? StColors.accent
            : StColors.warning;
        final missing = loading ? '加载中' : '未接入';
        return ListView(
          padding: const EdgeInsets.all(StSpace.lg),
          children: [
            Text('TOTP 策略', style: StType.display),
            const SizedBox(height: StSpace.sm),
            Text(
              '只读状态，不授权：不打开验证码仓库，也不授予生产授权。',
              style: StType.body.copyWith(color: StColors.mutedForeground),
            ),
            const SizedBox(height: StSpace.lg),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(StSpace.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.verified_user_outlined,
                          size: 20,
                          color: StColors.accent,
                        ),
                        const SizedBox(width: StSpace.sm),
                        const Expanded(
                          child: Text('策略快照', style: StType.label),
                        ),
                        Text(
                          badge,
                          style: StType.caption.copyWith(color: badgeColor),
                        ),
                      ],
                    ),
                    const SizedBox(height: StSpace.sm),
                    const Divider(color: StColors.divider),
                    _PolicyStatusRow(
                      label: '验证码仓库',
                      field: 'vault_open',
                      value: status == null ? missing : _bool(status.vaultOpen),
                    ),
                    _PolicyStatusRow(
                      label: '验证码账号数',
                      field: 'account_count',
                      value: status == null
                          ? missing
                          : '${status.accountCount}',
                    ),
                    _PolicyStatusRow(
                      label: '红钥匙需要生物识别',
                      field: 'red_key_requires_biometric',
                      value: status == null
                          ? missing
                          : _bool(status.redKeyRequiresBiometric),
                    ),
                    _PolicyStatusRow(
                      label: '绿钥匙需要声纹',
                      field: 'green_key_requires_voiceprint',
                      value: status == null
                          ? missing
                          : _bool(status.greenKeyRequiresVoiceprint),
                    ),
                    _PolicyStatusRow(
                      label: '生产授权已启用',
                      field: 'production_authorization_enabled',
                      value: status == null
                          ? missing
                          : _bool(status.productionAuthorizationEnabled),
                    ),
                  ],
                ),
              ),
            ),
            if (failed) ...[
              const SizedBox(height: StSpace.md),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(StSpace.md),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.warning_amber_rounded,
                        color: StColors.warning,
                      ),
                      const SizedBox(width: StSpace.sm),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('读取 TOTP 策略失败', style: StType.label),
                            const SizedBox(height: StSpace.xs),
                            Text(
                              _errorMessage(error),
                              style: StType.body.copyWith(
                                color: StColors.mutedForeground,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: StSpace.md),
            Text(
              loading
                  ? '正在读取 Rust Core 的只读快照…'
                  : failed
                  ? '未读取到 Rust Core 状态；以上显示未接入，不代表任何策略值。'
                  : '以上为 Rust Core 返回的只读快照；本页没有按钮或可修改的开关。',
              style: StType.caption.copyWith(color: StColors.mutedForeground),
            ),
          ],
        );
      },
    ),
  );

  static String _bool(bool value) => value ? 'true' : 'false';

  static String _errorMessage(Object? error) {
    if (error is rust.SoundTitleError) return error.message;
    if (error == null) return 'unknown error';
    return '$error';
  }
}

class _PolicyStatusRow extends StatelessWidget {
  const _PolicyStatusRow({
    required this.label,
    required this.field,
    required this.value,
  });

  final String label;
  final String field;
  final String value;

  @override
  Widget build(BuildContext context) {
    final missing = value == '未接入' || value == '加载中';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: StSpace.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: StType.body),
                const SizedBox(height: StSpace.xs),
                Text(
                  field,
                  style: StType.mono.copyWith(color: StColors.mutedForeground),
                ),
              ],
            ),
          ),
          const SizedBox(width: StSpace.sm),
          Text(
            value,
            style: StType.mono.copyWith(
              color: missing ? StColors.warning : StColors.foreground,
            ),
          ),
        ],
      ),
    );
  }
}
