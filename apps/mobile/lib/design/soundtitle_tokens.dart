import 'package:material_ui/material_ui.dart';

/// SoundTitle night palette — dark purple security-tech minimal style.
/// Single source of truth: docs/ui/vincham-mobile-ui-script.html.
abstract final class StColors {
  // ===== 颜色令牌 =====
  static const background = Color(0xFF0A0B1A); // 页面背景
  static const backgroundAlt = Color(0xFF0F111B); // 次级背景
  static const card = Color(0xFF1A1C26); // 卡片底色
  static const cardHi = Color(0xFF1C1E2B); // 卡片悬浮
  static const line = Color(0x0FFFFFFF); // rgba(255,255,255,0.06) 1px 描边

  static const foreground = Color(0xFFECEDF5); // 主文字
  static const mutedForeground = Color(0xFF9A9CAB); // 次文字
  static const textTertiary = Color(0xFF6B6D7C); // 三级文字 / 未选中 Tab

  static const accent = Color(0xFF6048D8); // 主强调实色
  static const accentHi = Color(0xFF7860F0); // 渐变高光
  static const accentDeep = Color(0xFF4830C0); // 渐变深色
  static const accentSoft = Color(0xFF544E79); // 弱强调紫灰
  static const accentText = Color(0xFFB4A8F5); // 选中 Tab / 图标高亮
  static const accentTint = Color(0x296048D8); // 紫 16% 底
  static const accentTintFaint = Color(0x1F6048D8); // 紫 12% 底

  static const ok = Color(0xFF3DDC97); // Active / Connected
  static const warning = Color(0xFFF0A94A); // Pending
  static const danger = Color(0xFFE5484D); // 危险

  // Four-state voice lamp semantic tokens (bright = connected, dark = disconnected).
  static const lampDarkRed = Color(0xFF7F1D1D);
  static const lampBrightRed = danger;
  static const lampDarkGreen = Color(0xFF166534);
  static const lampBrightGreen = ok;

  // Aliases kept for existing call sites.
  static const primary = accent;
  static const muted = backgroundAlt;
  static const divider = line;
  static const focus = foreground;
  static const redKey = danger;
  static const redKeySoft = Color(0xFF2A1418);
  static const greenKey = ok;
  static const greenKeySoft = Color(0xFF12261F);
  static const passcode = Color(0xFFFFFFFF);
  static const navSurface = Color(0xEB0A0B1A); // rgba(10,11,26,.92)
  static const track = Color(0x14FFFFFF); // 8% 白轨道
  static const chipSurface = Color(0x0DFFFFFF); // 5% 白胶囊底

  static const primaryGradient = <Color>[accentHi, accentDeep];
}

abstract final class StSpace {
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 16.0;
  static const lg = 24.0;
  static const xl = 32.0;
  static const xxl = 48.0;

  static const page = 18.0; // 页面左右内边距
  static const gap = 14.0; // 卡片间距
  static const cardPad = 16.0; // 卡片内边距
}

abstract final class StRadius {
  static const sm = 8.0;
  static const md = 12.0; // 按钮 / 输入
  static const lg = 16.0; // 卡片
  static const icon = 10.0; // 图标底板
  static const pill = 999.0;
}

abstract final class StMotion {
  static const fast = Duration(milliseconds: 160);
  static const standard = Duration(milliseconds: 240);
  static const page = Duration(milliseconds: 300);
}

abstract final class StShadows {
  /// Cards never use Material elevation; they use a 1px translucent border.
  static const card = <BoxShadow>[];
  static const none = <BoxShadow>[];

  /// Only the gradient primary button carries the purple glow.
  static const primaryGlow = <BoxShadow>[
    BoxShadow(
      color: Color(0x734830C0), // rgba(72,48,192,0.45)
      blurRadius: 24,
      offset: Offset(0, 8),
    ),
  ];

  static const key = <BoxShadow>[];
}

abstract final class StType {
  // Type scale from the design script.
  static const display = TextStyle(
    fontSize: 30,
    height: 1.15,
    fontWeight: FontWeight.w700,
    letterSpacing: 0.2,
    fontFamily: 'Noto Sans TC',
    color: StColors.foreground,
  );
  static const title = TextStyle(
    fontSize: 22,
    height: 1.25,
    fontWeight: FontWeight.w700,
    fontFamily: 'Noto Sans TC',
    color: StColors.foreground,
  );
  static const subtitle = TextStyle(
    fontSize: 14,
    height: 1.45,
    fontWeight: FontWeight.w400,
    fontFamily: 'Noto Sans TC',
    color: StColors.mutedForeground,
  );
  static const groupLabel = TextStyle(
    fontSize: 12,
    height: 1.35,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.6,
    fontFamily: 'Noto Sans TC',
    color: StColors.mutedForeground,
  );
  static const rowTitle = TextStyle(
    fontSize: 15,
    height: 1.35,
    fontWeight: FontWeight.w600,
    fontFamily: 'Noto Sans TC',
    color: StColors.foreground,
  );
  static const body = TextStyle(
    fontSize: 15,
    height: 1.5,
    fontWeight: FontWeight.w400,
    fontFamily: 'Noto Sans TC',
    color: StColors.foreground,
  );
  static const label = TextStyle(
    fontSize: 13,
    height: 1.3,
    fontWeight: FontWeight.w500,
    letterSpacing: 0.2,
    fontFamily: 'Noto Sans TC',
    color: StColors.foreground,
  );
  static const caption = TextStyle(
    fontSize: 12,
    height: 1.35,
    fontWeight: FontWeight.w500,
    fontFamily: 'Noto Sans TC',
    color: StColors.mutedForeground,
  );
  static const tab = TextStyle(
    fontSize: 11,
    height: 1.2,
    fontWeight: FontWeight.w500,
    fontFamily: 'Noto Sans TC',
  );
  static const mono = TextStyle(
    fontSize: 13,
    height: 1.4,
    fontFamily: 'RobotoMono',
    color: StColors.mutedForeground,
  );
  static const passcode = TextStyle(
    fontSize: 30,
    height: 1.2,
    fontWeight: FontWeight.w700,
    letterSpacing: 3,
    fontFamily: 'RobotoMono',
    color: StColors.passcode,
  );
  static const button = TextStyle(
    fontSize: 15,
    height: 1.2,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.2,
    fontFamily: 'Noto Sans TC',
    color: Colors.white,
  );
  static const buttonSecondary = TextStyle(
    fontSize: 14,
    height: 1.2,
    fontWeight: FontWeight.w600,
    fontFamily: 'Noto Sans TC',
    color: Color(0xFFCFC8FA),
  );
}
