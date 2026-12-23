import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:soundtitle/bridge/generated/error.dart';
import 'package:soundtitle/bridge/generated/ffi.dart' as core;
import 'package:soundtitle/bridge/generated/frb_generated.dart';
import 'package:soundtitle/bridge/generated/totp_vault.dart';

const seed20 = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ';
const uri = 'otpauth://totp/Example:me?secret=$seed20&issuer=Example';

Future<void> expectCode(
  Future<Object?> Function() action,
  SoundTitleErrorCode code,
) async {
  try {
    await action();
  } on SoundTitleError catch (error) {
    if (error.code == code) return;
    rethrow;
  }
  throw StateError('Expected $code');
}

Future<void> main(List<String> args) async {
  await SoundTitleBridge.init(externalLibrary: ExternalLibrary.open(args[0]));
  try {
    await run(args);
  } on SoundTitleError catch (error) {
    stderr.writeln('SoundTitleError ${error.code}: ${error.message}');
    rethrow;
  }
}

Future<void> run(List<String> args) async {
  final dir = args[1];
  final device = args[2];
  final key = args[3];
  final action = args[4];
  if (action == 'wrongdevice') {
    // The audit database rejects a foreign installation before the vault is reached.
    await expectCode(
      () => core.coreInitialize(storagePath: dir, deviceId: device),
      SoundTitleErrorCode.permissionDenied,
    );
    stdout.writeln('PASS $action');
    return;
  }
  await core.coreInitialize(storagePath: dir, deviceId: device);
  if (action == 'fresh') {
    await expectCode(core.totpListAccounts, SoundTitleErrorCode.keyNotReady);
    final opened = await core.totpOpenVault(deviceKeyB64: key);
    if (opened.accountCount != 0) throw StateError('vault should be empty');
    final account = await core.totpImportAccount(uri: uri);
    if (account.accountId.length != 32) throw StateError('bad account id');
    if ((await core.totpListAccounts()).length != 1) {
      throw StateError('list mismatch');
    }
    var shown = await core.totpShowCode(accountId: account.accountId);
    if (shown.remainingMs < 4000) {
      await Future<void>.delayed(
        Duration(milliseconds: shown.remainingMs + 500),
      );
      shown = await core.totpShowCode(accountId: account.accountId);
    }
    if (!RegExp(r'^\d{6}$').hasMatch(shown.code)) throw StateError('bad code');
    TotpReadResult? last;
    for (final unit in shown.code.codeUnits) {
      last = await core.totpHearDigit(
        accountId: account.accountId,
        digit: unit - 48,
      );
    }
    if (last?.status != 'complete') throw StateError('read did not complete');
    await expectCode(
      () => core.totpShowCode(accountId: account.accountId),
      SoundTitleErrorCode.challengeReplay,
    );
    stdout.writeln('ACCOUNT ${account.accountId}');
  } else if (action == 'seed') {
    final opened = await core.totpOpenVault(deviceKeyB64: key);
    if (opened.accountCount != 0) throw StateError('vault should be empty');
    final account = await core.totpImportAccount(uri: uri);
    stdout.writeln('ACCOUNT ${account.accountId}');
  } else if (action == 'restart') {
    final accountId = args[5];
    final opened = await core.totpOpenVault(deviceKeyB64: key);
    if (opened.accountCount != 1) throw StateError('account not restored');
    final list = await core.totpListAccounts();
    if (list.single.accountId != accountId) throw StateError('account changed');
    await expectCode(
      () => core.totpShowCode(accountId: accountId),
      SoundTitleErrorCode.challengeReplay,
    );
  } else if (action == 'remove') {
    final accountId = args[5];
    await core.totpOpenVault(deviceKeyB64: key);
    await core.totpRemoveAccount(accountId: accountId);
    if ((await core.totpListAccounts()).isNotEmpty) {
      throw StateError('remove failed');
    }
  } else if (action == 'wrongkey') {
    await expectCode(
      () => core.totpOpenVault(deviceKeyB64: key),
      SoundTitleErrorCode.keyNotReady,
    );
  } else if (action == 'damaged') {
    await expectCode(
      () => core.totpOpenVault(deviceKeyB64: key),
      SoundTitleErrorCode.cryptoFailure,
    );
  } else {
    throw StateError('unknown action');
  }
  stdout.writeln('PASS $action');
}
