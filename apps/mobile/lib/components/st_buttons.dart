import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';

/// 48px gradient primary button with the purple glow.
///
/// Wraps a real [FilledButton] so existing widget tests that locate
/// `FilledButton` ancestors keep working while the surface is the spec's
/// `#7860F0 → #4830C0` gradient with `0 8 24 rgba(72,48,192,.45)` glow.
class StPrimaryButton extends StatelessWidget {
  const StPrimaryButton({
    super.key,
    required this.label,
    this.onPressed,
    this.icon,
    this.height = 48,
    this.radius = StRadius.md,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final border = BorderRadius.circular(radius);
    return Container(
      height: height,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: enabled
              ? StColors.primaryGradient
              : const [Color(0xFF2A2C3D), Color(0xFF23253A)],
        ),
        borderRadius: border,
        boxShadow: enabled ? StShadows.primaryGlow : null,
      ),
      child: ClipRRect(
        borderRadius: border,
        child: FilledButton(
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            backgroundColor: Colors.transparent,
            disabledBackgroundColor: Colors.transparent,
            shadowColor: Colors.transparent,
            elevation: 0,
            minimumSize: Size(double.infinity, height),
            padding: EdgeInsets.zero,
            shape: RoundedRectangleBorder(borderRadius: border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 18, color: Colors.white),
                const SizedBox(width: 8),
              ],
              Flexible(child: Text(label, style: StType.button)),
            ],
          ),
        ),
      ),
    );
  }
}

/// 44px secondary button: purple 12% fill + 35% purple border.
/// Wraps a real [OutlinedButton] for test compatibility.
class StSecondaryButton extends StatelessWidget {
  const StSecondaryButton({
    super.key,
    required this.label,
    this.onPressed,
    this.icon,
    this.height = 44,
    this.radius = StRadius.md,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final border = BorderRadius.circular(radius);
    return SizedBox(
      height: height,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          backgroundColor: StColors.accentTintFaint,
          foregroundColor: const Color(0xFFCFC8FA),
          minimumSize: Size(double.infinity, height),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          side: const BorderSide(color: Color(0x597860F0), width: 1),
          shape: RoundedRectangleBorder(borderRadius: border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 18),
              const SizedBox(width: 8),
            ],
            Flexible(child: Text(label, style: StType.buttonSecondary)),
          ],
        ),
      ),
    );
  }
}

/// 32px ghost chip used for inline row actions (测试 / 删除).
class StGhostChip extends StatelessWidget {
  const StGhostChip({
    super.key,
    required this.label,
    this.onPressed,
    this.danger = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onPressed,
      child: Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: StColors.chipSurface,
          borderRadius: BorderRadius.circular(StRadius.pill),
          border: Border.all(color: StColors.line, width: 1),
        ),
        child: Text(
          label,
          style: StType.caption.copyWith(
            color: danger ? StColors.danger : StColors.mutedForeground,
          ),
        ),
      ),
    );
  }
}
