import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';
import 'st_card.dart';

/// Displays the server-reported 2x2 voice lamp without local pass/fail math.
class VinChamFourStateLamp extends StatelessWidget {
  const VinChamFourStateLamp({super.key, this.state, this.message, this.onRefresh});

  final Map<String, dynamic>? state;
  final String? message;
  final VoidCallback? onRefresh;

  static const Map<String, Color> _lampColors = {
    'dark_red': StColors.lampDarkRed,
    'bright_red': StColors.lampBrightRed,
    'dark_green': StColors.lampDarkGreen,
    'bright_green': StColors.lampBrightGreen,
  };

  static const Map<String, String> _fallbackLabels = {
    'dark_red': '暗红：未通过，未接通',
    'bright_red': '亮红：未通过，已接通',
    'dark_green': '暗绿：已通过，未接通',
    'bright_green': '亮绿：已通过，已接通',
  };

  @override
  Widget build(BuildContext context) {
    final rawLamp = state?['lamp'];
    final lamp = _lampColors.containsKey(rawLamp) ? rawLamp as String : 'dark_red';
    final color = _lampColors[lamp]!;
    final label = state?['lamp_label_pm'] is String
        ? state!['lamp_label_pm'] as String
        : _fallbackLabels[lamp]!;
    final connected = state?['connected'] == true;
    final note =
        message ??
        (state == null
            ? '未登录或后端未接通'
            : connected
            ? '采集与入库链路已接通'
            : '采集与入库链路未接通');
    return StCard(
      key: const ValueKey('vincham-four-state-lamp'),
      margin: EdgeInsets.zero,
      padding: const EdgeInsets.symmetric(
        horizontal: StSpace.cardPad,
        vertical: StSpace.xs,
      ),
      child: Row(
        children: [
          Container(
            key: ValueKey('vincham-lamp-$lamp'),
            width: 14,
            height: 14,
            margin: const EdgeInsets.only(right: StSpace.sm),
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(color: StColors.line),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label, style: StType.label),
                Text(note, style: StType.caption),
              ],
            ),
          ),
          if (onRefresh != null)
            SizedBox(
              width: 28,
              height: 28,
              child: IconButton(
                padding: EdgeInsets.zero,
                tooltip: '刷新声纹状态',
                onPressed: onRefresh,
                icon: const Icon(
                  Icons.refresh,
                  size: 16,
                  color: StColors.mutedForeground,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
