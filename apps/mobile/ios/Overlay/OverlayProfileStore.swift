import Foundation
import Security

/// Reads the local protected overlay profile and the trusted Gate authority key
/// from the Keychain. The profile is never accepted from Dart arguments beyond
/// the profileId.
enum OverlayProfileStore {
  private static let authorityKeyAccountPrefix = "authority."

  static func loadProfileData(profileId: String) -> Result<Data, OverlayProfileError> {
    guard OverlayProfileValidator.isValidProfileId(profileId) else {
      return .failure(OverlayProfileError(code: "invalid_profile_id", message: "profileId has invalid characters"))
    }
    return loadKeychainData(account: profileId, missingCode: "profile_not_found",
                            missingMessage: "no protected overlay profile for this profileId")
  }

  /// Trusted Gate Ed25519 public key for this profile. Stored separately from
  /// the profile itself so a profile envelope cannot carry its own authority.
  static func loadAuthorityPublicKey(profileId: String) -> Result<Data, OverlayProfileError> {
    guard OverlayProfileValidator.isValidProfileId(profileId) else {
      return .failure(OverlayProfileError(code: "invalid_profile_id", message: "profileId has invalid characters"))
    }
    let result = loadKeychainData(
      account: authorityKeyAccountPrefix + profileId,
      missingCode: "authorization_key_missing",
      missingMessage: "no trusted Gate authority key is provisioned for this profileId")
    switch result {
    case .success(let data):
      guard data.count == 32 else {
        return .failure(OverlayProfileError(code: "authorization_invalid", message: "stored Gate authority key is not 32 bytes"))
      }
      return .success(data)
    case .failure(let error):
      return .failure(error)
    }
  }

  /// Provisioning entry points for the trusted configuration importer.
  /// Both items are written with AfterFirstUnlockThisDeviceOnly in the shared
  /// keychain access group.
  @discardableResult
  static func saveProfileData(_ data: Data, profileId: String) -> Result<Void, OverlayProfileError> {
    guard OverlayProfileValidator.isValidProfileId(profileId) else {
      return .failure(OverlayProfileError(code: "invalid_profile_id", message: "profileId has invalid characters"))
    }
    return saveKeychainData(data, account: profileId)
  }

  @discardableResult
  static func saveAuthorityPublicKey(_ key: Data, profileId: String) -> Result<Void, OverlayProfileError> {
    guard OverlayProfileValidator.isValidProfileId(profileId) else {
      return .failure(OverlayProfileError(code: "invalid_profile_id", message: "profileId has invalid characters"))
    }
    guard key.count == 32 else {
      return .failure(OverlayProfileError(code: "authorization_invalid", message: "Gate authority key must be 32 bytes"))
    }
    return saveKeychainData(key, account: authorityKeyAccountPrefix + profileId)
  }

  // MARK: - Native device identity and session (never leaves the device)

  private static let deviceAccountPrefix = "device."
  private static let sessionAccountPrefix = "session."

  /// Loads the locally generated device identity for this profile. The Ed25519
  /// identity key and the WireGuard private key exist only in this Keychain
  /// item and are never returned by any channel method.
  static func loadDeviceRecord(profileId: String) -> Result<OverlayDeviceRecord, OverlayProfileError> {
    guard OverlayProfileValidator.isValidProfileId(profileId) else {
      return .failure(OverlayProfileError(code: "invalid_profile_id", message: "profileId has invalid characters"))
    }
    switch loadKeychainData(
      account: deviceAccountPrefix + profileId,
      missingCode: "device_identity_missing",
      missingMessage: "no native device identity for this profileId")
    {
    case .success(let data):
      guard let record = OverlayDeviceRecord.decode(data) else {
        return .failure(OverlayProfileError(code: "device_identity_invalid", message: "stored device identity is malformed"))
      }
      return .success(record)
    case .failure(let error):
      return .failure(error)
    }
  }

  @discardableResult
  static func saveDeviceRecord(_ record: OverlayDeviceRecord, profileId: String)
    -> Result<Void, OverlayProfileError>
  {
    guard OverlayProfileValidator.isValidProfileId(profileId) else {
      return .failure(OverlayProfileError(code: "invalid_profile_id", message: "profileId has invalid characters"))
    }
    guard let data = record.encode() else {
      return .failure(OverlayProfileError(code: "device_identity_invalid", message: "device identity could not be encoded"))
    }
    return saveKeychainData(data, account: deviceAccountPrefix + profileId)
  }

  static func saveSession(_ session: OverlayDeviceSession, profileId: String)
    -> Result<Void, OverlayProfileError>
  {
    guard OverlayProfileValidator.isValidProfileId(profileId) else {
      return .failure(OverlayProfileError(code: "invalid_profile_id", message: "profileId has invalid characters"))
    }
    guard let data = session.encode() else {
      return .failure(OverlayProfileError(code: "session_invalid", message: "session could not be encoded"))
    }
    return saveKeychainData(data, account: sessionAccountPrefix + profileId)
  }

  static func loadSession(profileId: String) -> Result<OverlayDeviceSession, OverlayProfileError> {
    guard OverlayProfileValidator.isValidProfileId(profileId) else {
      return .failure(OverlayProfileError(code: "invalid_profile_id", message: "profileId has invalid characters"))
    }
    switch loadKeychainData(
      account: sessionAccountPrefix + profileId,
      missingCode: "session_missing",
      missingMessage: "no device session for this profileId")
    {
    case .success(let data):
      guard let session = OverlayDeviceSession.decode(data) else {
        return .failure(OverlayProfileError(code: "session_invalid", message: "stored session is malformed"))
      }
      return .success(session)
    case .failure(let error):
      return .failure(error)
    }
  }

  /// Stores the independent trust anchor (pinned Gate Ed25519 public key) for a
  /// profile. It is written before importing any signed profile and is never
  /// copied from a profile envelope.
  static func savePinnedAuthorityKey(_ key: Data, profileId: String) -> Result<Void, OverlayProfileError> {
    saveAuthorityPublicKey(key, profileId: profileId)
  }

  // MARK: - Local authorization removal (revocation)

  private static func deleteKeychainData(account: String) -> Result<Void, OverlayProfileError> {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: OverlayConstants.keychainService,
      kSecAttrAccount as String: account,
    ]
    if let accessGroup = keychainAccessGroup() {
      query[kSecAttrAccessGroup as String] = accessGroup
    }
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      return .failure(
        OverlayProfileError(
          code: "profile_delete_failed",
          message: "keychain delete failed with status \(status)"
        ))
    }
    return .success(())
  }

  /// Deletes the stored signed profile, device session, and device identity
  /// for this profileId. Used after a confirmed Gate revocation so the local
  /// authorization is immediately inactive. The pinned trust anchor
  /// (`authority.<profileId>`) is kept: it identifies the Gate, not the device.
  @discardableResult
  static func removeLocalAuthorization(profileId: String) -> Result<Void, OverlayProfileError> {
    guard OverlayProfileValidator.isValidProfileId(profileId) else {
      return .failure(OverlayProfileError(code: "invalid_profile_id", message: "profileId has invalid characters"))
    }
    var firstError: OverlayProfileError?
    for account in [profileId, sessionAccountPrefix + profileId, deviceAccountPrefix + profileId] {
      if case .failure(let error) = deleteKeychainData(account: account), firstError == nil {
        firstError = error
      }
    }
    if let firstError = firstError { return .failure(firstError) }
    return .success(())
  }

  // MARK: - Keychain primitives

  private static func loadKeychainData(
    account: String,
    missingCode: String,
    missingMessage: String
  ) -> Result<Data, OverlayProfileError> {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: OverlayConstants.keychainService,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    if let accessGroup = keychainAccessGroup() {
      query[kSecAttrAccessGroup as String] = accessGroup
    }
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    switch status {
    case errSecSuccess:
      guard let data = item as? Data, !data.isEmpty else {
        return .failure(OverlayProfileError(code: "profile_invalid", message: "stored overlay item is empty"))
      }
      return .success(data)
    case errSecItemNotFound:
      return .failure(OverlayProfileError(code: missingCode, message: missingMessage))
    case errSecMissingEntitlement:
      return .failure(
        OverlayProfileError(
          code: "keychain_entitlement_missing",
          message: "keychain access group entitlement is not available"
        ))
    default:
      return .failure(
        OverlayProfileError(
          code: "profile_unavailable",
          message: "keychain read failed with status \(status)"
        ))
    }
  }

  private static func saveKeychainData(_ data: Data, account: String) -> Result<Void, OverlayProfileError> {
    var base: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: OverlayConstants.keychainService,
      kSecAttrAccount as String: account,
    ]
    if let accessGroup = keychainAccessGroup() {
      base[kSecAttrAccessGroup as String] = accessGroup
    }
    SecItemDelete(base as CFDictionary)
    var attributes = base
    attributes[kSecValueData as String] = data
    attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let status = SecItemAdd(attributes as CFDictionary, nil)
    guard status == errSecSuccess else {
      return .failure(
        OverlayProfileError(
          code: "profile_store_failed",
          message: "keychain write failed with status \(status)"
        ))
    }
    return .success(())
  }

  /// The shared keychain access group is expanded by Xcode (`$(AppIdentifierPrefix)`)
  /// in both targets' Info.plist. If it is absent, the default group is used and a
  /// cross-target read will fail closed with `keychain_entitlement_missing`.
  private static func keychainAccessGroup() -> String? {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "OverlayKeychainAccessGroup") as? String,
      !group.isEmpty,
      !group.contains("$(")
    else {
      return nil
    }
    return group
  }
}
