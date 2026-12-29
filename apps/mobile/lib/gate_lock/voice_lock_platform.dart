import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Platform hooks for "can't switch away" while gate is locked.
///
/// Android: screen pinning via `startLockTask()`. Without device-owner
/// provisioning this is user screen pinning, which the user can still leave
/// by holding Back + Overview; it does stop ordinary app switching.
/// iOS: apps cannot block app switching; only user-enabled Guided Access can.
/// Windows: handled by the desktop shell, which watches
/// `GateVoiceLockController.isLocked` (fullscreen always-on-top). It cannot
/// block Ctrl+Alt+Del.
abstract final class VoiceLockPlatform {
  static const MethodChannel channel = MethodChannel(
    'com.soundtitle.soundtitle/platform',
  );

  static bool get supportsScreenPinning =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<bool> startPinning() async {
    if (!supportsScreenPinning) return false;
    try {
      return await channel.invokeMethod<bool>('startLockTask') ?? false;
    } on Object {
      return false;
    }
  }

  static Future<void> stopPinning() async {
    if (!supportsScreenPinning) return;
    try {
      await channel.invokeMethod<bool>('stopLockTask');
    } on Object {
      // Ignore: pinning may never have started.
    }
  }
}
