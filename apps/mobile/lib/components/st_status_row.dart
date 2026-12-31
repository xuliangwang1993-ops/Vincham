import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';

/// Status list row: 34x34 icon plate + title + subtitle + status pill + chevron.
/// Rows are 56px tall and separated by 1px lines, so a card holds several
/// [StStatusRow]s inside a single [Column] without nested cards.
///
/// Built on [ListTile] so existing widget tests that locate ListTile entries
/// keep working.
class StStatusRow extends StatelessWidget {
  const StStatusRow({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.trailingPill,
    this.trailing,
    this.onTap,
    this.subtitleKey,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? trailingPill;
  final Widget? trailing;
  final VoidCallback? onTap;
  final Key? subtitleKey;

  @override
  Widget build(BuildContext context) {
    Widget? trail;
    if (trailingPill != null || trailing != null) {
      trail = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ?trailingPill,
          if (trailingPill != null && trailing != null)
            const SizedBox(width: 8),
          ?trailing,
          if (onTap != null)
            const Padding(
              padding: EdgeInsets.only(left: 6),
              child: Icon(
                Icons.chevron_right,
                size: 18,
                color: StColors.textTertiary,
              ),
            ),
        ],
      );
    } else if (onTap != null) {
      trail = const Icon(
        Icons.chevron_right,
        size: 18,
        color: StColors.textTertiary,
      );
    }
    return ListTile(
      onTap: onTap,
      splashColor: StColors.accentTintFaint,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: StSpace.cardPad,
        vertical: 2,
      ),
      minLeadingWidth: 34,
      minVerticalPadding: 10,
      leading: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: StColors.accentTint,
          borderRadius: BorderRadius.circular(StRadius.icon),
        ),
        child: Icon(icon, size: 18, color: StColors.accentText),
      ),
      title: Text(
        title,
        style: StType.rowTitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        subtitle,
        key: subtitleKey,
        style: StType.caption,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: trail,
    );
  }
}

/// Status pill with a small colored dot (Connected / Pending / Active).
class StStatusPill extends StatelessWidget {
  const StStatusPill({
    super.key,
    required this.label,
    this.dotColor = StColors.ok,
  });

  final String label;
  final Color dotColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(
        color: StColors.line,
        borderRadius: BorderRadius.circular(StRadius.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(label, style: StType.caption),
        ],
      ),
    );
  }
}
