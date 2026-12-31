import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';

/// Fixed 4-tab bottom bar, 64px tall, rgba(10,11,26,.92) with a 1px top line.
/// Selected state only changes color (#B4A8F5); no indicator pill.
///
/// Built on [NavigationBar] with a transparent indicator so the shell keeps
/// its existing Material semantics/tests while looking like the design script.
class StTabBar extends StatelessWidget {
  const StTabBar({
    super.key,
    required this.selectedIndex,
    required this.onSelected,
    required this.items,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final List<StTabItem> items;

  @override
  Widget build(BuildContext context) {
    final bar = NavigationBarTheme(
      data: NavigationBarThemeData(
        backgroundColor: StColors.navSurface,
        indicatorColor: Colors.transparent,
        elevation: 0,
        height: 64,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            size: 22,
            color: states.contains(WidgetState.disabled)
                ? StColors.textTertiary.withValues(alpha: 0.4)
                : states.contains(WidgetState.selected)
                ? StColors.accentText
                : StColors.textTertiary,
          ),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => StType.tab.copyWith(
            color: states.contains(WidgetState.disabled)
                ? StColors.textTertiary.withValues(alpha: 0.4)
                : states.contains(WidgetState.selected)
                ? StColors.accentText
                : StColors.textTertiary,
          ),
        ),
      ),
      child: NavigationBar(
        selectedIndex: selectedIndex,
        onDestinationSelected: onSelected,
        destinations: [
          for (final item in items)
            NavigationDestination(
              icon: Icon(item.icon),
              selectedIcon: Icon(item.icon),
              label: item.label,
              enabled: item.enabled,
            ),
        ],
      ),
    );
    return DecoratedBox(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: StColors.line, width: 1)),
      ),
      child: bar,
    );
  }
}

class StTabItem {
  const StTabItem({
    required this.icon,
    required this.label,
    this.enabled = true,
  });

  final IconData icon;
  final String label;
  final bool enabled;
}
