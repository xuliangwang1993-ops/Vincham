import 'package:flutter_test/flutter_test.dart';
import 'package:soundtitle/app.dart';

void main() {
  testWidgets('SoundTitle red key home renders its locked visual baseline', (
    tester,
  ) async {
    await tester.pumpWidget(const SoundTitleApp());
    expect(find.text('SoundTitle'), findsOneWidget);
    expect(find.text('红钥匙'), findsOneWidget);
    expect(find.text('首日保护已启用'), findsOneWidget);
    expect(find.text('注册进度 1 / 5'), findsOneWidget);
    expect(find.text('继续注册'), findsOneWidget);
  });
}
