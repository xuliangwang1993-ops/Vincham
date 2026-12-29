import Foundation

/// Pure helpers shared by the provisioning flow, the tunnel provider and the
/// unit tests. Nothing here touches Keychain, the network or the VPN manager.
enum OverlayProvisioningSupport {
  static let authDomain = "vincham.gate-network.auth.v1"

  static func nowMs() -> Int64 {
    Int64(Date().timeIntervalSince1970 * 1000)
  }

  /// Exact bytes signed by the device for A-line `finish_auth`:
  /// `vincham.gate-network.auth.v1\n<device_id>\n<nonce>` (no trailing newline).
  static func authMessage(deviceId: String, nonce: String) -> Data {
    Data("\(authDomain)\n\(deviceId)\n\(nonce)".utf8)
  }

  /// Merges the device-local WireGuard private key into the Gate-signed profile
  /// object. `privateKey` is not covered by the Gate signature; any value that
  /// arrived in the Gate response is ignored and replaced by the local key.
  static func mergeLocalPrivateKey(
    signedProfile: [String: Any],
    localPrivateKey: String
  ) -> [String: Any] {
    var merged = signedProfile
    merged["privateKey"] = localPrivateKey
    return merged
  }

  /// Returns the profile object without `privateKey` for Gate verification
  /// (`verify_route_authorization` does not sign or need the private key).
  static func stripPrivateKey(_ profile: [String: Any]) -> [String: Any] {
    var stripped = profile
    stripped.removeValue(forKey: "privateKey")
    return stripped
  }

  /// The Gate response's `authority_public_key` is only a claimed key; it must
  /// equal the independently pinned trust anchor. A missing response key is not
  /// a match failure by itself because the pinned anchor is always what verifies
  /// the signature; a different key is rejected.
  static func responseAuthorityMatches(
    responseKeyBase64: String?,
    pinnedKey: Data
  ) -> Bool {
    guard let responseKeyBase64 = responseKeyBase64, !responseKeyBase64.isEmpty else {
      return true
    }
    guard let responseKey = Data(base64Encoded: responseKeyBase64), responseKey == pinnedKey else {
      return false
    }
    return true
  }

  static func base64Key(_ data: Data) -> String {
    data.base64EncodedString()
  }

  enum AuthorizationState: Equatable {
    case valid
    case expired
    case notYetValid
  }

  static func authorizationState(nowMs: Int64, authorizedAtMs: Int64, expiresAtMs: Int64) -> AuthorizationState {
    if nowMs < authorizedAtMs { return .notYetValid }
    if nowMs > expiresAtMs { return .expired }
    return .valid
  }

  /// Gate error reasons that mean the authorization/ACL/device is definitively
  /// no longer valid and the tunnel must stop. Transport errors are not listed
  /// and are retried; the local expiry timer still bounds the tunnel lifetime.
  static func isDefinitiveRevocation(code: String) -> Bool {
    switch code {
    case "device_revoked",
      "route_authorization_denied",
      "route_authorization_expired",
      "permission_denied",
      "gate_closed",
      "not_found":
      return true
    default:
      return false
    }
  }

  /// Stable error codes surfaced to Dart; whether the user can retry by calling
  /// provision/connect again.
  /// Only the device installed for this profile may be revoked through
  /// `revokeCurrentProfile`.
  static func isOwnDevice(installedDeviceId: String, requestedDeviceId: String) -> Bool {
    !installedDeviceId.isEmpty && installedDeviceId == requestedDeviceId
  }

  static func isConfigurationFailure(code: String) -> Bool {
    switch code {
    case "bootstrap_missing",
      "gate_url_missing",
      "gate_url_invalid",
      "enrollment_required",
      "enrollment_token_missing",
      "authorization_key_missing",
      "authorization_key_invalid",
      "authority_mismatch",
      "device_identity_missing",
      "device_identity_store_failed",
      "profile_missing":
      return true
    default:
      return false
    }
  }
}

/// Pure builder for the non-secret `overlayProfiles` device list. Inputs are the
/// raw A-line `discover` and `list_acls` results; every field the Gate did not
/// report is emitted as JSON null, never guessed.
enum OverlayAuthorizedDeviceList {
  static func build(
    discover: [[String: Any]]?,
    acls: [[String: Any]]?,
    ownDeviceId: String
  ) -> [[String: Any]] {
    buildPeers(discover: discover, acls: acls, ownDeviceId: ownDeviceId)
  }

  /// Full form: `ownPresence` is the A-line `heartbeat` result (device_id,
  /// virtual_ip, online, revoked), `ownProfile` is the validated local profile
  /// (deviceId, interfaceAddress) and `ownDisplayName` is the bootstrap's
  /// registered display name. The own device entry (marked
  /// `isCurrentDevice: true`) is included first so Dart knows which device
  /// `revokeCurrentProfile` may target; all other entries are authorized peers.
  static func build(
    discover: [[String: Any]]?,
    acls: [[String: Any]]?,
    ownDeviceId: String,
    ownPresence: [String: Any]?,
    ownProfile: OverlayValidatedProfile?,
    ownDisplayName: String? = nil
  ) -> [[String: Any]] {
    var devices: [[String: Any]] = []
    if !ownDeviceId.isEmpty {
      var ip: Any = NSNull()
      if let value = ownPresence?["virtual_ip"] as? String, !value.isEmpty {
        ip = value
      } else if let profile = ownProfile {
        let address = profile.interfaceAddress.split(separator: "/").first.map(String.init) ?? ""
        if !address.isEmpty { ip = address }
      }
      let online: Any = ownPresence?["online"] as? Bool ?? NSNull()
      let revoked: Bool = ownPresence?["revoked"] as? Bool ?? false
      let display: Any = {
        if let value = ownDisplayName, !value.isEmpty { return value }
        return NSNull()
      }()
      devices.append([
        "deviceId": ownDeviceId,
        "display": display,
        "displayName": display,
        "ip": ip,
        "virtualIp": ip,
        "sshPort": NSNull(),
        "online": online,
        "allowsSsh": NSNull(),
        "aclIds": NSNull(),
        "revoked": revoked,
        "isCurrentDevice": true,
      ])
    }
    devices.append(contentsOf: buildPeers(discover: discover, acls: acls, ownDeviceId: ownDeviceId))
    return devices
  }

  private static func buildPeers(
    discover: [[String: Any]]?,
    acls: [[String: Any]]?,
    ownDeviceId: String
  ) -> [[String: Any]] {
    var aclIdsByDevice: [String: [String]] = [:]
    var orderedIds: [String] = []
    if let acls = acls {
      for acl in acls {
        if acl["revoked"] as? Bool == true { continue }
        if acl["expired"] as? Bool == true { continue }
        if let expires = (acl["expires_at_ms"] as? NSNumber)?.int64Value,
          expires < OverlayProvisioningSupport.nowMs()
        {
          continue
        }
        guard let target = acl["to_device_id"] as? String, !target.isEmpty, target != ownDeviceId else {
          continue
        }
        let aclId = acl["acl_id"] as? String ?? ""
        if !orderedIds.contains(target) { orderedIds.append(target) }
        if !aclId.isEmpty {
          aclIdsByDevice[target, default: []].append(aclId)
        }
      }
    }
    var discoveredById: [String: [String: Any]] = [:]
    if let discover = discover {
      for entry in discover {
        guard let id = entry["device_id"] as? String, !id.isEmpty, id != ownDeviceId else { continue }
        discoveredById[id] = entry
        if !orderedIds.contains(id) { orderedIds.append(id) }
      }
    }

    // Which devices have an active SSH-capable ACL (ssh or *).
    var sshAclAllowed = Set<String>()
    if let acls = acls {
      for acl in acls {
        if acl["revoked"] as? Bool == true || acl["expired"] as? Bool == true { continue }
        if let expires = (acl["expires_at_ms"] as? NSNumber)?.int64Value,
          expires < OverlayProvisioningSupport.nowMs()
        {
          continue
        }
        let service = acl["service"] as? String ?? ""
        if service == "ssh" || service == "*", let target = acl["to_device_id"] as? String {
          sshAclAllowed.insert(target)
        }
      }
    }

    var devices: [[String: Any]] = []
    for id in orderedIds {
      let entry = discoveredById[id]
      let display: Any = {
        guard let value = entry?["display_name"] as? String, !value.isEmpty else { return NSNull() }
        return value
      }()
      let ip: Any = {
        guard let value = entry?["virtual_ip"] as? String, !value.isEmpty else { return NSNull() }
        return value
      }()
      let online: Any = {
        guard let entry = entry, let value = entry["online"] as? Bool else { return NSNull() }
        return value
      }()
      var discoveredSshPort: Int?
      if let services = entry?["services"] as? [[String: Any]] {
        for service in services {
          let proto = service["protocol"] as? String ?? ""
          let name = service["name"] as? String ?? ""
          if proto == "ssh" || name == "ssh" || name.hasPrefix("ssh-") {
            if let port = service["port"] as? NSNumber, port.intValue > 0 {
              discoveredSshPort = port.intValue
              break
            }
          }
        }
      }
      let sshPort: Any = discoveredSshPort.map { $0 } ?? NSNull()
      // Whether SSH is authorized: known from either source when available,
      // unknown (null) only when both list_acls and discover were unavailable.
      let allowsSsh: Any = {
        if acls == nil && entry == nil { return NSNull() }
        if sshAclAllowed.contains(id) { return true }
        if discoveredSshPort != nil { return true }
        return false
      }()
      let aclIdsValue: Any = acls == nil ? NSNull() : (aclIdsByDevice[id] ?? [])
      // Emit both the agreed field names (display/ip) and the aliases the
      // Flutter model accepts (displayName/virtualIp). All values are display
      // data only; unknown values are JSON null, never guessed.
      let revoked: Any = {
        guard let entry = entry, let value = entry["revoked"] as? Bool else { return NSNull() }
        return value
      }()
      devices.append([
        "deviceId": id,
        "display": display,
        "displayName": display,
        "ip": ip,
        "virtualIp": ip,
        "sshPort": sshPort,
        "online": online,
        "allowsSsh": allowsSsh,
        "aclIds": aclIdsValue,
        "revoked": revoked,
        "isCurrentDevice": false,
      ])
    }
    return devices
  }
}

/// Lifecycle decision helpers used by the tunnel provider's timers.
enum OverlayTunnelLifecycle {
  static func expiryDelayMilliseconds(nowMs: Int64, expiresAtMs: Int64) -> Int64 {
    max(0, expiresAtMs - nowMs)
  }

  static func shouldExpire(nowMs: Int64, expiresAtMs: Int64) -> Bool {
    nowMs >= expiresAtMs
  }

  static func shouldStopAfterVerifyFailure(code: String) -> Bool {
    OverlayProvisioningSupport.isDefinitiveRevocation(code: code)
  }
}
