import 'package:flutter/services.dart';

/// Reads the 32-byte TOTP vault key from the platform secure store.
///
/// Android keeps it wrapped by an Android Keystore key; iOS keeps it in the
/// Keychain (`ThisDeviceOnly`, not backed up). The key is never written to
/// app files or preferences in plaintext.
abstract final class SecureKeyChannel {
  static const MethodChannel channel = MethodChannel(
    'com.soundtitle.soundtitle/platform',
  );

  /// Returns base64 of the vault key, or null when the secure store is unavailable.
  static Future<String?> vaultKey() async {
    try {
      final key = await channel.invokeMethod<String>('getOrCreateVaultKey');
      if (key == null) return null;
      final trimmed = key.trim();
      return trimmed.isEmpty ? null : trimmed;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}
