import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';

class StMeter extends StatelessWidget {
  const StMeter({
    super.key,
    required this.value,
    required this.label,
    this.color = StColors.accentHi,
  });
  final double value;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$label ${(value * 100).round()}%',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: StType.caption),
        const SizedBox(height: StSpace.sm),
        ClipRRect(
          borderRadius: BorderRadius.circular(StRadius.pill),
          child: LinearProgressIndicator(
            value: value.clamp(0, 1),
            minHeight: 6,
            color: color,
            backgroundColor: StColors.track,
          ),
        ),
      ],
    ),
  );
}
