import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';

enum KeyColorView { red, green }

class StKeyBadge extends StatelessWidget {
  const StKeyBadge({super.key, required this.color, required this.label});
  final KeyColorView color;
  final String label;

  @override
  Widget build(BuildContext context) {
    final isGreen = color == KeyColorView.green;
    final tone = isGreen ? StColors.greenKey : StColors.redKey;
    final soft = isGreen ? StColors.greenKeySoft : StColors.redKeySoft;
    return Semantics(
      label: '$label钥匙状态',
      child: Container(
        constraints: const BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.symmetric(
          horizontal: StSpace.md,
          vertical: StSpace.sm,
        ),
        decoration: BoxDecoration(
          color: soft,
          borderRadius: BorderRadius.circular(StRadius.pill),
          border: Border.all(color: tone.withValues(alpha: 0.7)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isGreen ? Icons.vpn_key_rounded : Icons.key_rounded,
              color: tone,
              size: 18,
            ),
            const SizedBox(width: StSpace.sm),
            Text(label, style: StType.label.copyWith(color: tone)),
          ],
        ),
      ),
    );
  }
}
