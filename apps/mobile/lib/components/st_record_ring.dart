import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';

/// Recording ring: ~55% of screen width outer ring with a purple gradient
/// progress arc, card-colored inner disc and a linear mic icon, followed by
/// 12 sound-wave bars and a hint line.
class StRecordRing extends StatelessWidget {
  const StRecordRing({
    super.key,
    required this.progress,
    required this.hint,
    this.onTap,
    this.icon = Icons.mic_none,
  });

  final double progress;
  final String hint;
  final VoidCallback? onTap;
  final IconData icon;

  static const List<double> _barHeights = <double>[
    6,
    12,
    18,
    9,
    14,
    7,
    16,
    10,
    5,
    13,
    8,
    15,
  ];

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final width = mq.size.width;
    // ~55% of screen width, capped by short viewports so the page still fits.
    var diameter = (width * 0.55).clamp(140.0, 220.0);
    if (mq.size.height < 700) diameter = diameter.clamp(140.0, 150.0);
    final ring = SizedBox(
      width: diameter,
      height: diameter,
      child: CustomPaint(
        painter: _RingPainter(progress: progress.clamp(0.0, 1.0)),
        child: Center(
          child: Icon(icon, size: 42, color: StColors.accentText),
        ),
      ),
    );
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ring,
          const SizedBox(height: 14),
          SizedBox(
            height: 18,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final h in _barHeights)
                  Container(
                    width: 3,
                    height: h,
                    margin: const EdgeInsets.symmetric(horizontal: 1.5),
                    decoration: BoxDecoration(
                      color: StColors.accentHi.withValues(alpha: 0.75),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Text(hint, style: StType.label.copyWith(color: StColors.mutedForeground)),
        ],
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({required this.progress});

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final outer = size.width / 2;
    final stroke = (size.width * 0.115).clamp(14.0, 24.0);
    final inner = outer - stroke;

    // Base ring (card color disc inside).
    final disc = Paint()..color = StColors.card;
    canvas.drawCircle(center, inner, disc);

    // Track ring.
    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = StColors.line;
    canvas.drawCircle(center, outer - stroke / 2, track);

    if (progress <= 0) return;

    final rect = Rect.fromCircle(center: center, radius: outer - stroke / 2);
    final sweep = 2 * math.pi * progress;
    // Start at 210 degrees (top-left) like the design mock.
    const start = -math.pi * 0.75;
    final gradient = SweepGradient(
      startAngle: start,
      endAngle: start + sweep,
      colors: const [StColors.accentHi, StColors.accentDeep],
    );
    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.butt
      ..shader = gradient.createShader(rect);
    canvas.drawArc(rect, start, sweep, false, arc);
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) =>
      oldDelegate.progress != progress;
}
