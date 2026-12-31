import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';
import '../port/port_backend_client.dart';
import 'st_card.dart';

/// Displays the three-stage voiceprint maturity key (Red -> Yellow shadow -> Green).
/// The key icon colour shifts smoothly from red (0.0) through yellow (0.5) to green (1.0).
class PortGreenKeyBadge extends StatelessWidget {
  const PortGreenKeyBadge({super.key, required this.status});

  final PortKeyStatus status;

  static Color colorForScore(double score, String stage) {
    final s = score.clamp(0.0, 1.0);
    const red = StColors.redKey;
    const yellow = StColors.warning;
    const green = StColors.greenKey;
    if (stage == 'green' && s >= 0.90) {
      return green;
    }
    if (s <= 0.5) {
      return Color.lerp(red, yellow, s * 2.0) ?? red;
    }
    // Stay below full green until stage == 'green'
    final t = ((s - 0.5) / 0.5).clamp(0.0, 0.75);
    return Color.lerp(yellow, green, t) ?? yellow;
  }

  String get _stageTitle => switch (status.stage) {
    'green' => '绿钥匙（可作单步通行凭证）',
    'yellow' => '黄钥匙（影子验证观察期）',
    _ => '红钥匙（声纹成长期）',
  };

  @override
  Widget build(BuildContext context) {
    final keyColor = colorForScore(status.maturityScore, status.stage);
    final pct = (status.maturityScore * 100).round();
    return StCard(
      padding: const EdgeInsets.all(StSpace.cardPad),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: keyColor.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(StRadius.icon),
            ),
            child: Icon(Icons.vpn_key_rounded, color: keyColor, size: 22),
          ),
          const SizedBox(width: StSpace.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('$_stageTitle · $pct%', style: StType.rowTitle),
                const SizedBox(height: StSpace.xs),
                ClipRRect(
                  borderRadius: BorderRadius.circular(StRadius.pill),
                  child: LinearProgressIndicator(
                    value: status.maturityScore,
                    color: keyColor,
                    backgroundColor: StColors.track,
                    minHeight: 6,
                  ),
                ),
                if (status.shadowMode) ...[
                  const SizedBox(height: StSpace.xs),
                  Text(
                    '安全期：${status.yellowDaysElapsed.toStringAsFixed(1)}/${status.yellowDaysRequired} 天 · '
                    '一致核验 ${status.yellowAgreeCount}/${status.yellowAgreeRequired} 次（零分歧晋升绿钥匙）',
                    style: StType.caption,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
