import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';

/// Red key hanging from the top like a palace lantern.
/// Dark red and dim until the identity is verified.
class RedLanternKey extends StatelessWidget {
  const RedLanternKey({super.key, this.lit = false, this.progress = 0});

  final bool lit;
  final double progress;

  @override
  Widget build(BuildContext context) {
    final base = lit ? StColors.danger : const Color(0xFF3A1A20);
    final glow = lit ? const Color(0x66E5484D) : const Color(0x223A1A20);
    return Column(
      children: [
        Container(width: 2, height: 18, color: const Color(0x66FFFFFF)),
        Container(
          width: 92,
          height: 116,
          decoration: BoxDecoration(
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(44),
              bottom: Radius.circular(22),
            ),
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [base.withValues(alpha: 0.55), base],
            ),
            boxShadow: [
              BoxShadow(color: glow, blurRadius: 34, spreadRadius: 4),
            ],
            border: Border.all(color: const Color(0x55FFD9A0), width: 1.5),
          ),
          child: Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.lock_outline,
                  color: const Color(0xFFFFD9A0),
                  size: 26,
                ),
                const SizedBox(height: 6),
                Text(
                  '红钥匙',
                  style: StType.caption.copyWith(
                    color: const Color(0xFFFFD9A0),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          lit ? '已点亮' : '未验证',
          style: StType.caption.copyWith(
            color: lit ? StColors.danger : StColors.mutedForeground,
          ),
        ),
      ],
    );
  }
}

/// Green key sunk at the bottom like jade in gold.
/// Dim until the sampling is full; a wound-up spring otherwise.
class GreenJadeKey extends StatelessWidget {
  const GreenJadeKey({super.key, this.progress = 0, this.lit = false});

  final double progress;
  final bool lit;

  @override
  Widget build(BuildContext context) {
    final t = progress.clamp(0.0, 1.0);
    final jade = lit ? StColors.ok : const Color(0xFF1E5C4A);
    return Container(
      height: 64,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(32),
        border: Border.all(color: const Color(0xFFC9A45C), width: 2),
        gradient: LinearGradient(colors: [jade.withValues(alpha: 0.55), jade]),
        boxShadow: [
          BoxShadow(
            color: jade.withValues(alpha: lit ? 0.55 : 0.18),
            blurRadius: lit ? 28 : 12,
          ),
        ],
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          Text(
            lit ? '绿钥匙 · 已上弦' : '绿钥匙 · 上弦 ${(t * 100).round()}%',
            style: StType.label.copyWith(color: const Color(0xFFE8D9A8)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: t,
                minHeight: 8,
                backgroundColor: const Color(0x33FFFFFF),
                color: const Color(0xFFC9A45C),
              ),
            ),
          ),
          if (lit)
            const Padding(
              padding: EdgeInsets.only(left: 8),
              child: Icon(Icons.lock_open_rounded, color: Color(0xFFC9A45C)),
            ),
        ],
      ),
    );
  }
}

/// Flying tourbillon ring showing the sampling round (0..5).
class TourbillonRing extends StatelessWidget {
  const TourbillonRing({super.key, required this.round, this.total = 5});

  final int round;
  final int total;

  @override
  Widget build(BuildContext context) {
    final t = (round / total).clamp(0.0, 1.0);
    return SizedBox(
      width: 64,
      height: 64,
      child: Stack(
        alignment: Alignment.center,
        children: [
          SizedBox(
            width: 64,
            height: 64,
            child: CircularProgressIndicator(
              value: t,
              strokeWidth: 4,
              color: StColors.accentHi,
              backgroundColor: StColors.track,
            ),
          ),
          Text('$round/$total', style: StType.caption),
        ],
      ),
    );
  }
}
