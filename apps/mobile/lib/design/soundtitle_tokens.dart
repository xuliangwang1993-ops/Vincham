import 'package:material_ui/material_ui.dart';

abstract final class StColors {
  static const background = Color(0xFF0F172A);
  static const foreground = Color(0xFFFFFFFF);
  static const card = Color(0xFF192134);
  static const muted = Color(0xFF10192E);
  static const mutedForeground = Color(0xFF94A3B8);
  static const primary = Color(0xFF1E3A5F);
  static const accent = Color(0xFF059669);
  static const redKey = Color(0xFFDC2626);
  static const redKeySoft = Color(0xFF451A1A);
  static const greenKey = Color(0xFF10B981);
  static const greenKeySoft = Color(0xFF12352C);
  static const warning = Color(0xFFF59E0B);
  static const divider = Color(0xFF29354D);
  static const focus = Color(0xFFFFFFFF);
}

abstract final class StSpace {
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 16.0;
  static const lg = 24.0;
  static const xl = 32.0;
  static const xxl = 48.0;
}

abstract final class StRadius {
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const pill = 999.0;
}

abstract final class StMotion {
  static const fast = Duration(milliseconds: 160);
  static const standard = Duration(milliseconds: 240);
  static const page = Duration(milliseconds: 320);
}

abstract final class StShadows {
  static const card = <BoxShadow>[
    BoxShadow(color: Color(0x33000000), blurRadius: 18, offset: Offset(0, 8)),
  ];
  static const key = <BoxShadow>[
    BoxShadow(color: Color(0x66059669), blurRadius: 24, spreadRadius: -8),
  ];
}

abstract final class StType {
  // Master: heading Noto Serif TC, body Noto Sans TC.
  static const display = TextStyle(
    fontSize: 30,
    height: 1.15,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.4,
    fontFamily: 'Noto Serif TC',
  );
  static const title = TextStyle(
    fontSize: 22,
    height: 1.25,
    fontWeight: FontWeight.w700,
    fontFamily: 'Noto Serif TC',
  );
  static const body = TextStyle(
    fontSize: 16,
    height: 1.5,
    fontWeight: FontWeight.w400,
    fontFamily: 'Noto Sans TC',
  );
  static const label = TextStyle(
    fontSize: 13,
    height: 1.3,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.3,
    fontFamily: 'Noto Sans TC',
  );
  static const caption = TextStyle(
    fontSize: 12,
    height: 1.35,
    fontWeight: FontWeight.w400,
    fontFamily: 'Noto Sans TC',
  );
  static const mono = TextStyle(
    fontSize: 13,
    height: 1.4,
    fontFamily: 'RobotoMono',
  );
}
