import CryptoKit
import Foundation
import Security

/// Local device identity for one overlay profile. Both keys are generated on
/// this device and stored only in the shared Keychain item; the Ed25519 private
/// key is used for Gate challenge/response, the WireGuard private key is
/// merged into the signed profile right before it is written to Keychain and
/// read by the tunnel extension. Neither private key ever crosses Dart.
struct OverlayDeviceIdentity: Equatable {
  /// Raw 32-byte Ed25519 seed (private), base64.
  let identitySecretB64: String
  /// Raw 32-byte Ed25519 public key, base64. Registered with the Gate as
  /// `public_key_b64`.
  let identityPublicB64: String
  /// WireGuard private key, base64. Stays on this device only.
  let wireguardPrivateB64: String
  /// WireGuard public key, base64. Registered with the Gate as
  /// `wireguard_public_key`; the Gate only ever sees this public half.
  let wireguardPublicB64: String
}

struct OverlayDeviceRecord: Equatable {
  let identity: OverlayDeviceIdentity
  let deviceId: String
  let virtualIp: String?
  let registeredAtMs: Int64

  var encodeJSON: [String: Any] {
    var dict: [String: Any] = [
      "version": 1,
      "identitySecretB64": identity.identitySecretB64,
      "identityPublicB64": identity.identityPublicB64,
      "wireguardPrivateB64": identity.wireguardPrivateB64,
      "wireguardPublicB64": identity.wireguardPublicB64,
      "deviceId": deviceId,
      "registeredAtMs": registeredAtMs,
    ]
    if let virtualIp = virtualIp { dict["virtualIp"] = virtualIp }
    return dict
  }

  func encode() -> Data? {
    try? JSONSerialization.data(withJSONObject: encodeJSON, options: [])
  }

  static func decode(_ data: Data) -> OverlayDeviceRecord? {
    guard let dict = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
      let secret = dict["identitySecretB64"] as? String,
      let publicKey = dict["identityPublicB64"] as? String,
      let wgPrivate = dict["wireguardPrivateB64"] as? String,
      let wgPublic = dict["wireguardPublicB64"] as? String,
      let deviceId = dict["deviceId"] as? String, !deviceId.isEmpty,
      let secretData = Data(base64Encoded: secret), secretData.count == 32,
      let publicData = Data(base64Encoded: publicKey), publicData.count == 32,
      let wgPrivateData = Data(base64Encoded: wgPrivate), wgPrivateData.count == 32,
      let wgPublicData = Data(base64Encoded: wgPublic), wgPublicData.count == 32
    else {
      return nil
    }
    return OverlayDeviceRecord(
      identity: OverlayDeviceIdentity(
        identitySecretB64: secret,
        identityPublicB64: publicKey,
        wireguardPrivateB64: wgPrivate,
        wireguardPublicB64: wgPublic
      ),
      deviceId: deviceId,
      virtualIp: dict["virtualIp"] as? String,
      registeredAtMs: (dict["registeredAtMs"] as? NSNumber)?.int64Value ?? 0
    )
  }
}

struct OverlayDeviceSession: Equatable {
  let deviceId: String
  let sessionCredential: String
  let expiresAtMs: Int64

  var encodeJSON: [String: Any] {
    [
      "version": 1,
      "deviceId": deviceId,
      "sessionCredential": sessionCredential,
      "expiresAtMs": expiresAtMs,
    ]
  }

  func encode() -> Data? {
    try? JSONSerialization.data(withJSONObject: encodeJSON, options: [])
  }

  static func decode(_ data: Data) -> OverlayDeviceSession? {
    guard let dict = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
      let deviceId = dict["deviceId"] as? String, !deviceId.isEmpty,
      let credential = dict["sessionCredential"] as? String, !credential.isEmpty,
      let expiresAtMs = (dict["expiresAtMs"] as? NSNumber)?.int64Value
    else {
      return nil
    }
    return OverlayDeviceSession(deviceId: deviceId, sessionCredential: credential, expiresAtMs: expiresAtMs)
  }
}

/// Identity generation and challenge signing using CryptoKit. Key generation
/// uses the system CSPRNG via CryptoKit/SecRandomCopyBytes; no key ever leaves
/// this process or is logged.
enum OverlayIdentityCrypto {
  static func generateIdentity() -> OverlayDeviceIdentity? {
    let signingKey = Curve25519.Signing.PrivateKey()
    let secretData = signingKey.rawRepresentation
    let publicData = signingKey.publicKey.rawRepresentation
    guard let wireguard = generateWireGuardKeyPair() else { return nil }
    return OverlayDeviceIdentity(
      identitySecretB64: secretData.base64EncodedString(),
      identityPublicB64: publicData.base64EncodedString(),
      wireguardPrivateB64: wireguard.privateKeyB64,
      wireguardPublicB64: wireguard.publicKeyB64
    )
  }

  /// Generates an X25519 key pair with SecRandomCopyBytes and derives the
  /// WireGuard public key with CryptoKit (Curve25519.KeyAgreement).
  static func generateWireGuardKeyPair() -> (privateKeyB64: String, publicKeyB64: String)? {
    var seed = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, seed.count, &seed) == errSecSuccess else {
      return nil
    }
    // Apply the WireGuard private-key clamping (RFC 7748) exactly like
    // `wg genkey` does, so the stored key and derived public key match the
    // canonical WireGuard representation. CryptoKit rejects an all-zero key,
    // so treat that as a generation failure and fail closed.
    seed[0] &= 248
    seed[31] &= 127
    seed[31] |= 64
    let raw = Data(seed)
    guard let privateKey = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw) else {
      return nil
    }
    let publicKey = privateKey.publicKey.rawRepresentation
    return (raw.base64EncodedString(), publicKey.base64EncodedString())
  }

  /// Signs A-line's auth message with the stored Ed25519 identity key.
  static func signAuth(identity: OverlayDeviceIdentity, deviceId: String, nonce: String) -> String? {
    guard let secret = Data(base64Encoded: identity.identitySecretB64), secret.count == 32,
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: secret)
    else {
      return nil
    }
    let message = OverlayProvisioningSupport.authMessage(deviceId: deviceId, nonce: nonce)
    guard let signature = try? key.signature(for: message) else { return nil }
    return signature.base64EncodedString()
  }

  /// True when the stored identity's public key matches its secret key.
  static func identityMatchesPublicKey(_ identity: OverlayDeviceIdentity) -> Bool {
    guard let secret = Data(base64Encoded: identity.identitySecretB64), secret.count == 32,
      let pub = Data(base64Encoded: identity.identityPublicB64), pub.count == 32,
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: secret)
    else {
      return false
    }
    return key.publicKey.rawRepresentation == pub
  }

  /// True when the stored WireGuard private key derives the stored public key.
  static func wireGuardKeyPairMatches(_ identity: OverlayDeviceIdentity) -> Bool {
    guard let priv = Data(base64Encoded: identity.wireguardPrivateB64), priv.count == 32,
      let pub = Data(base64Encoded: identity.wireguardPublicB64), pub.count == 32,
      let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: priv)
    else {
      return false
    }
    return key.publicKey.rawRepresentation == pub
  }
}
