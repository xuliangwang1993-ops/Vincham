import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';

/// One-time passcode card body: monospace 30px code + purple progress bar.
class StPasscode extends StatelessWidget {
  const StPasscode({
    super.key,
    required this.code,
    required this.progress,
    this.label = '一次性口令',
    this.footerLeft,
    this.footerRight,
    this.onTap,
  });

  final String code;
  final double progress;
  final String? label;
  final String? footerLeft;
  final String? footerRight;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final fraction = progress.clamp(0.0, 1.0);
    final content = SizedBox(
      width: double.infinity,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (label != null)
            Text(label!.toUpperCase(), style: StType.groupLabel),
          const SizedBox(height: 8),
          Text(
            code,
            key: const ValueKey('st-passcode-code'),
            style: StType.passcode,
          ),
          const SizedBox(height: 12),
          Container(
            height: 6,
            width: double.infinity,
            decoration: BoxDecoration(
              color: StColors.track,
              borderRadius: BorderRadius.circular(3),
            ),
            alignment: Alignment.centerLeft,
            child: FractionallySizedBox(
              widthFactor: fraction,
              child: Container(
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: StColors.primaryGradient,
                  ),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          ),
          if (footerLeft != null || footerRight != null) ...[
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(footerLeft ?? '', style: StType.caption),
                Text(footerRight ?? '', style: StType.caption),
              ],
            ),
          ],
        ],
      ),
    );
    if (onTap == null) return content;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: content,
    );
  }
}
