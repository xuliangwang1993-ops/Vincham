import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';

/// Read-only snapshot mirrored from Rust `TotpPolicyStatus` (`totp_vault.rs`).
///
/// It carries no mutation or authorization capability: the page only renders
/// what the core reports and never opens the vault or grants authorization.
class TotpPolicySnapshot {
  const TotpPolicySnapshot({
    required this.vaultOpen,
    required this.accountCount,
    required this.redKeyRequiresBiometric,
    required this.greenKeyRequiresVoiceprint,
    this.productionAuthorizationEnabled = false,
  });

  final bool vaultOpen;
  final int accountCount;
  final bool redKeyRequiresBiometric;
  final bool greenKeyRequiresVoiceprint;
  final bool productionAuthorizationEnabled;
}

/// Read-only TOTP policy page.
///
/// The generated FRB binding does not expose `get_totp_policy_status` yet, so
/// [snapshot] stays null until the bridge is regenerated; the page then shows
/// `未接入` for every field instead of inventing a value.
class TotpPolicyPage extends StatelessWidget {
  const TotpPolicyPage({super.key, this.snapshot});

  final TotpPolicySnapshot? snapshot;

  @override
  Widget build(BuildContext context) {
    final status = snapshot;
    final connected = status != null;
    return Scaffold(
      appBar: AppBar(title: const Text('TOTP 策略', style: StType.title)),
      body: ListView(
        padding: const EdgeInsets.all(StSpace.lg),
        children: [
          Text('TOTP 策略', style: StType.display),
          const SizedBox(height: StSpace.sm),
          Text(
            '只读状态；不打开验证码仓库，也不授予生产授权。',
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
                      const Expanded(child: Text('策略快照', style: StType.label)),
                      Text(
                        connected ? '只读' : '未接入',
                        style: StType.caption.copyWith(
                          color: connected ? StColors.accent : StColors.warning,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: StSpace.sm),
                  const Divider(color: StColors.divider),
                  _PolicyStatusRow(
                    label: '验证码仓库',
                    field: 'vault_open',
                    value: status == null ? null : _bool(status.vaultOpen),
                  ),
                  _PolicyStatusRow(
                    label: '验证码账号数',
                    field: 'account_count',
                    value: status == null ? null : '${status.accountCount}',
                  ),
                  _PolicyStatusRow(
                    label: '红钥匙需要生物识别',
                    field: 'red_key_requires_biometric',
                    value: status == null
                        ? null
                        : _bool(status.redKeyRequiresBiometric),
                  ),
                  _PolicyStatusRow(
                    label: '绿钥匙需要声纹',
                    field: 'green_key_requires_voiceprint',
                    value: status == null
                        ? null
                        : _bool(status.greenKeyRequiresVoiceprint),
                  ),
                  _PolicyStatusRow(
                    label: '生产授权已启用',
                    field: 'production_authorization_enabled',
                    value: status == null
                        ? null
                        : _bool(status.productionAuthorizationEnabled),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: StSpace.md),
          Text(
            connected
                ? '以上为 Rust Core 的只读快照；本页没有可修改的开关。'
                : '桥接尚未生成 get_totp_policy_status；接入前不显示策略值。',
            style: StType.caption.copyWith(color: StColors.mutedForeground),
          ),
        ],
      ),
    );
  }

  static String _bool(bool value) => value ? 'true' : 'false';
}

class _PolicyStatusRow extends StatelessWidget {
  const _PolicyStatusRow({
    required this.label,
    required this.field,
    required this.value,
  });

  final String label;
  final String field;
  final String? value;

  @override
  Widget build(BuildContext context) {
    final shown = value;
    final missing = shown == null;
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
            missing ? '未接入' : shown,
            style: StType.mono.copyWith(
              color: missing ? StColors.warning : StColors.foreground,
            ),
          ),
        ],
      ),
    );
  }
}
