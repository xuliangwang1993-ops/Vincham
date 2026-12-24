import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:soundtitle/account/account_identity.dart';

void main() {
  test('account identity round-trips through the store', () async {
    final dir = Directory.systemTemp.createTempSync('st-account-');
    addTearDown(() => dir.deleteSync(recursive: true));
    expect(await AccountIdentityStore.read(dir.path), isNull);
    await AccountIdentityStore.write(
      dir.path,
      const AccountIdentity(subject: 'subject-1', email: 'a@example.com'),
    );
    final loaded = await AccountIdentityStore.read(dir.path);
    expect(loaded?.subject, 'subject-1');
    expect(loaded?.email, 'a@example.com');
    await AccountIdentityStore.clear(dir.path);
    expect(await AccountIdentityStore.read(dir.path), isNull);
  });

  test('invalid stored identity is ignored', () async {
    final dir = Directory.systemTemp.createTempSync('st-account-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/soundtitle/account-identity.json');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('{broken');
    expect(await AccountIdentityStore.read(dir.path), isNull);
  });
}
