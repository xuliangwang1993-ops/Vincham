import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:soundtitle/bridge/generated/frb_generated.dart';
import 'package:soundtitle/bridge/generated/error.dart';
import 'package:soundtitle/bridge/generated/key_state.dart';
import 'package:soundtitle/bridge/generated/ffi.dart' as core;

Future<void> denied(
  Future<Object?> Function() action,
  SoundTitleErrorCode code,
) async {
  try {
    await action();
  } on SoundTitleError catch (e) {
    if (e.code == code) return;
    rethrow;
  }
  throw StateError('Expected denial');
}

Future<void> main(List<String> args) async {
  await SoundTitleBridge.init(
    externalLibrary: ExternalLibrary.open(args.first),
  );
  try {
    await denied(core.getKeyStatus, SoundTitleErrorCode.internal);
    Future<void> init() =>
        core.coreInitialize(storagePath: args[1], deviceId: args[2]);
    if (args[3] == 'wrong') {
      await denied(init, SoundTitleErrorCode.permissionDenied);
      await denied(core.getKeyStatus, SoundTitleErrorCode.internal);
    } else if (args[3] == 'damaged') {
      await denied(init, SoundTitleErrorCode.auditChainInvalid);
      await denied(core.getKeyStatus, SoundTitleErrorCode.internal);
    } else {
      await init();
      final key = await core.getKeyStatus();
      if (key.state != KeyState.redDayOne || key.enrollmentRound != 0) {
        throw StateError('Unexpected status');
      }
      await denied(
        () => core.startEnrollment(phraseId: 'check'),
        SoundTitleErrorCode.permissionDenied,
      );
      if (!await core.verifyAuditChain()) {
        throw StateError('Audit integrity failure');
      }
    }
  } finally {
    SoundTitleBridge.dispose();
  }
  stdout.writeln('PASS ${args[3]}');
}
