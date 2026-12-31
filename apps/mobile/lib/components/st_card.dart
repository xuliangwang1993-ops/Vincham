import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';

/// 16px rounded card, 1px translucent border, no Material elevation.
class StCard extends StatelessWidget {
  const StCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(StSpace.cardPad),
    this.onTap,
    this.margin,
    this.color,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry? margin;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final content = Padding(padding: padding, child: child);
    return Container(
      margin: margin,
      decoration: BoxDecoration(
        color: color ?? StColors.card,
        borderRadius: BorderRadius.circular(StRadius.lg),
        border: Border.all(color: StColors.line, width: 1),
      ),
      child: Material(
        color: Colors.transparent,
        child: onTap == null
            ? content
            : InkWell(
                onTap: onTap,
                borderRadius: BorderRadius.circular(StRadius.lg),
                splashColor: StColors.accentTintFaint,
                highlightColor: StColors.accentTintFaint,
                child: content,
              ),
      ),
    );
  }
}
