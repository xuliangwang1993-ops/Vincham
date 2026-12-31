import CryptoKit
import Foundation

/// One Gate-authorized exact peer route. `allowedIP` is always a /32 inside
/// the signed virtual pool; `endpoint` is the relay/data endpoint for that peer.
struct OverlayAuthorizedPeer: Equatable {
  let publicKey: String
  let allowedIP: String
  let endpoint: String
  let persistentKeepAlive: UInt16?
}

/// Fully validated, immutable tunnel profile. Only values that passed strict
/// validation (including the Gate Ed25519 authorization signature) are stored
/// here; no raw dictionary is carried past this type.
struct OverlayValidatedProfile: Equatable {
  let profileId: String
  let authorityId: String
  let deviceId: String
  let name: String?
  let privateKey: String
  let virtualCidr: String
  let gateway: String
  let interfaceAddress: String
  let peers: [OverlayAuthorizedPeer]
  let mtu: UInt16
  let authorizedAtMs: Int64
  let expiresAtMs: Int64

  static let maxProfileBytes = 32 * 1024
  static let maxPeers = 16
  static let defaultMTU: UInt16 = 1280
}

enum OverlayProfileValidator {
  static let authorizationDomain = "vincham.overlay.route-authorization.v1"
  static let signatureAlgorithm = "ed25519"

  /// profileId is only an identifier; reject anything that is not a short
  /// ASCII token so it cannot be used to probe arbitrary Keychain accounts.
  static func isValidProfileId(_ text: String) -> Bool {
    isValidToken(text)
  }

  static func isValidToken(_ text: String) -> Bool {
    guard !text.isEmpty, text.count <= 128 else { return false }
    return text.allSatisfy { ch in
      ch.isASCII && (ch.isLetter || ch.isNumber || ch == "." || ch == "_" || ch == "-")
    }
  }

  /// Canonical bytes covered by the Gate's Ed25519 authorization signature.
  /// Callers and the Gate exporter must build exactly this string; the format is
  /// documented in docs/overlay-ios.md.
  static func authorizationPayload(
    protocolName: String,
    profileId: String,
    authorityId: String,
    deviceId: String,
    virtualCidr: String,
    gateway: String,
    interfaceAddress: String,
    mtu: UInt16,
    peers: [OverlayAuthorizedPeer],
    authorizedAtMs: Int64,
    expiresAtMs: Int64
  ) -> Data {
    var lines: [String] = []
    lines.append(authorizationDomain)
    lines.append("protocol=\(protocolName)")
    lines.append("profileId=\(profileId)")
    lines.append("authorityId=\(authorityId)")
    lines.append("deviceId=\(deviceId)")
    lines.append("virtualCidr=\(virtualCidr)")
    lines.append("gateway=\(gateway)")
    lines.append("interfaceAddress=\(interfaceAddress)")
    lines.append("mtu=\(mtu)")
    let sortedPeers = peers.sorted {
      if $0.allowedIP != $1.allowedIP { return $0.allowedIP < $1.allowedIP }
      return $0.publicKey < $1.publicKey
    }
    for peer in sortedPeers {
      lines.append(
        "peer=\(peer.publicKey)|\(peer.allowedIP)|\(peer.endpoint)|\(peer.persistentKeepAlive ?? 0)")
    }
    lines.append("authorizedAtMs=\(authorizedAtMs)")
    lines.append("expiresAtMs=\(expiresAtMs)")
    return Data(lines.joined(separator: "\n").utf8)
  }

  static func validate(
    _ data: Data,
    expectedProfileId: String,
    authorityPublicKey: Data?,
    nowMs: Int64,
    localAddresses: [UInt32]
  ) -> Result<OverlayValidatedProfile, OverlayProfileError> {
    guard isValidProfileId(expectedProfileId) else {
      return .failure(OverlayProfileError(code: "invalid_profile_id", message: "profileId has invalid characters"))
    }
    guard data.count > 0, data.count <= OverlayValidatedProfile.maxProfileBytes else {
      return .failure(OverlayProfileError(code: "profile_invalid", message: "profile is empty or too large"))
    }
    let object: Any
    do {
      object = try JSONSerialization.jsonObject(with: data, options: [])
    } catch {
      return .failure(OverlayProfileError(code: "profile_invalid", message: "profile is not valid JSON"))
    }
    guard let dict = object as? [String: Any] else {
      return .failure(OverlayProfileError(code: "profile_invalid", message: "profile root must be an object"))
    }
    guard let profileId = dict["profileId"] as? String, profileId == expectedProfileId else {
      return .failure(
        OverlayProfileError(code: "profile_mismatch", message: "stored profileId does not match requested profileId"))
    }
    // The trust anchor is pinned independently (bootstrap / Keychain). A profile
    // that tries to carry its own authority key is rejected outright.
    for forbiddenKey in ["authorityPublicKey", "authorityKey", "trustAnchor", "gatePublicKey"] {
      if dict[forbiddenKey] != nil && !(dict[forbiddenKey] is NSNull) {
        return .failure(
          OverlayProfileError(
            code: "profile_untrusted_authority",
            message: "profile must not carry its own authority key field (\(forbiddenKey))"
          ))
      }
    }
    guard let protocolName = dict["protocol"] as? String, protocolName == OverlayConstants.gateProtocol else {
      return .failure(
        OverlayProfileError(
          code: "protocol_unsupported",
          message: "profile protocol must be \(OverlayConstants.gateProtocol)"
        ))
    }
    guard let authorityId = dict["authorityId"] as? String, isValidToken(authorityId) else {
      return .failure(OverlayProfileError(code: "profile_invalid", message: "authorityId is missing or invalid"))
    }
    guard let deviceId = dict["deviceId"] as? String, isValidToken(deviceId) else {
      return .failure(OverlayProfileError(code: "profile_invalid", message: "deviceId is missing or invalid"))
    }
    if let name = dict["name"], !(name is String), !(name is NSNull) {
      return .failure(OverlayProfileError(code: "profile_invalid", message: "name must be a string"))
    }

    // ---- Virtual pool (Gate-configured; not fixed to 100.64.0.0/10) ----
    guard let virtualCidrText = dict["virtualCidr"] as? String,
      let pool = OverlayIPv4CIDR(virtualCidrText)
    else {
      return .failure(OverlayProfileError(code: "cidr_missing", message: "virtualCidr is required"))
    }
    guard pool.isCanonicalNetwork else {
      return .failure(OverlayProfileError(code: "cidr_invalid", message: "virtualCidr must be a canonical network CIDR"))
    }
    guard pool.isUsableVirtualPool else {
      return .failure(
        OverlayProfileError(
          code: "cidr_invalid",
          message: "virtualCidr prefix or range is not a usable overlay pool"
        ))
    }
    for local in localAddresses where pool.contains(local) {
      return .failure(
        OverlayProfileError(
          code: "cidr_conflict",
          message: "virtualCidr overlaps a local interface address (\(OverlayIPv4CIDR.formatIPv4(local)))"
        ))
    }
    let expectedGateway = pool.networkAddress + 1
    let expectedGatewayText = OverlayIPv4CIDR.formatIPv4(expectedGateway)
    guard let gatewayText = dict["gateway"] as? String, gatewayText == expectedGatewayText else {
      return .failure(
        OverlayProfileError(
          code: "gateway_mismatch",
          message: "gateway must be the first host of virtualCidr (\(expectedGatewayText))"
        ))
    }
    let hostRange = pool.hostRange
    guard hostRange.first <= hostRange.last else {
      return .failure(OverlayProfileError(code: "cidr_invalid", message: "virtualCidr has no assignable hosts"))
    }
    guard let interfaceText = dict["interfaceAddress"] as? String,
      let interfaceCidr = OverlayIPv4CIDR(interfaceText),
      interfaceCidr.prefix == 32,
      interfaceCidr.address >= hostRange.first,
      interfaceCidr.address <= hostRange.last
    else {
      return .failure(
        OverlayProfileError(
          code: "address_out_of_pool",
          message: "interfaceAddress must be a /32 inside the virtualCidr host range"
        ))
    }

    guard let privateKey = dict["privateKey"] as? String, isValidWireGuardKey(privateKey) else {
      return .failure(OverlayProfileError(code: "profile_invalid", message: "privateKey must be a 32-byte base64 or hex key"))
    }

    var mtu = OverlayValidatedProfile.defaultMTU
    if let raw = dict["mtu"], !(raw is NSNull) {
      guard let number = raw as? NSNumber, !(raw is Bool),
        number.doubleValue == number.doubleValue.rounded(),
        number.intValue >= 1280, number.intValue <= 1500
      else {
        return .failure(OverlayProfileError(code: "profile_invalid", message: "mtu must be an integer between 1280 and 1500"))
      }
      mtu = UInt16(number.intValue)
    }

    // ---- Authorized exact peer routes ----
    guard let peersRaw = dict["peers"] as? [[String: Any]], !peersRaw.isEmpty,
      peersRaw.count <= OverlayValidatedProfile.maxPeers
    else {
      return .failure(OverlayProfileError(code: "peers_missing", message: "peers must be a non-empty object array"))
    }
    var peers: [OverlayAuthorizedPeer] = []
    var seenRoutes = Set<UInt32>()
    var seenKeys = Set<String>()
    for peerDict in peersRaw {
      guard let publicKey = peerDict["publicKey"] as? String, isValidWireGuardKey(publicKey) else {
        return .failure(OverlayProfileError(code: "profile_invalid", message: "peer publicKey must be a 32-byte base64 or hex key"))
      }
      guard let allowedText = peerDict["allowedIP"] as? String,
        let allowed = OverlayIPv4CIDR(allowedText)
      else {
        return .failure(OverlayProfileError(code: "route_invalid", message: "peer allowedIP is missing or malformed"))
      }
      guard allowed.prefix == 32, allowed.isCanonicalNetwork else {
        return .failure(
          OverlayProfileError(
            code: "route_not_exact",
            message: "only exact /32 peer routes are authorized; default and subnet routes are rejected"
          ))
      }
      guard allowed.address >= hostRange.first, allowed.address <= hostRange.last else {
        return .failure(
          OverlayProfileError(
            code: "route_out_of_pool",
            message: "peer allowedIP is outside the virtualCidr host range"
          ))
      }
      guard allowed.address != interfaceCidr.address else {
        return .failure(OverlayProfileError(code: "route_out_of_pool", message: "peer allowedIP equals this device interface address"))
      }
      guard seenRoutes.insert(allowed.address).inserted else {
        return .failure(OverlayProfileError(code: "route_duplicate", message: "duplicate peer allowedIP"))
      }
      guard seenKeys.insert(publicKey).inserted else {
        return .failure(OverlayProfileError(code: "profile_invalid", message: "duplicate peer publicKey"))
      }
      guard let endpoint = peerDict["endpoint"] as? String, let parsedEndpoint = OverlayEndpoint(endpoint) else {
        return .failure(OverlayProfileError(code: "profile_invalid", message: "peer endpoint must be host:port"))
      }
      var keepAlive: UInt16?
      if let raw = peerDict["persistentKeepAlive"], !(raw is NSNull) {
        guard let number = raw as? NSNumber, !(raw is Bool),
          number.doubleValue == number.doubleValue.rounded(),
          number.intValue >= 0, number.intValue <= 65535
        else {
          return .failure(
            OverlayProfileError(code: "profile_invalid", message: "peer persistentKeepAlive must be an integer between 0 and 65535"))
        }
        keepAlive = UInt16(number.intValue)
      }
      // Re-emit canonical texts in the signed payload domain: dotted-quad /32
      // and host:port. Gate's exporter must produce the same canonical strings.
      peers.append(
        OverlayAuthorizedPeer(
          publicKey: publicKey,
          allowedIP: "\(OverlayIPv4CIDR.formatIPv4(allowed.address))/32",
          endpoint: "\(parsedEndpoint.host):\(parsedEndpoint.port)",
          persistentKeepAlive: keepAlive
        ))
    }

    if let dnsRaw = dict["dns"], !(dnsRaw is NSNull) {
      guard let dns = dnsRaw as? [String] else {
        return .failure(OverlayProfileError(code: "profile_invalid", message: "dns must be a string array"))
      }
      if !dns.isEmpty {
        return .failure(
          OverlayProfileError(
            code: "dns_not_supported",
            message: "dns is not supported in minimal-routing mode; leave dns empty"
          ))
      }
    }

    // ---- Authorization window ----
    guard let authorizedAtMs = int64Value(dict["authorizedAtMs"]), let expiresAtMs = int64Value(dict["expiresAtMs"]) else {
      return .failure(OverlayProfileError(code: "authorization_invalid", message: "authorization timestamps are missing or invalid"))
    }
    guard expiresAtMs > authorizedAtMs else {
      return .failure(OverlayProfileError(code: "authorization_invalid", message: "expiresAtMs must be after authorizedAtMs"))
    }
    guard nowMs >= authorizedAtMs else {
      return .failure(OverlayProfileError(code: "authorization_not_yet_valid", message: "authorization is not valid yet"))
    }
    guard nowMs <= expiresAtMs else {
      return .failure(OverlayProfileError(code: "authorization_expired", message: "Gate authorization has expired"))
    }

    // ---- Gate Ed25519 signature ----
    guard let authorityPublicKey = authorityPublicKey, authorityPublicKey.count == 32 else {
      return .failure(
        OverlayProfileError(
          code: "authorization_key_missing",
          message: "no trusted Gate authority key is provisioned for this profileId"
        ))
    }
    guard let authorization = dict["authorization"] as? [String: Any],
      let algorithm = authorization["algorithm"] as? String,
      algorithm == signatureAlgorithm,
      let signatureText = authorization["signature"] as? String,
      let signature = Data(base64Encoded: signatureText),
      signature.count == 64
    else {
      return .failure(OverlayProfileError(code: "authorization_missing", message: "Gate ed25519 authorization signature is missing"))
    }
    let payload = authorizationPayload(
      protocolName: protocolName,
      profileId: profileId,
      authorityId: authorityId,
      deviceId: deviceId,
      virtualCidr: virtualCidrText,
      gateway: gatewayText,
      interfaceAddress: interfaceText,
      mtu: mtu,
      peers: peers,
      authorizedAtMs: authorizedAtMs,
      expiresAtMs: expiresAtMs
    )
    let verified: Bool
    do {
      let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: authorityPublicKey)
      verified = publicKey.isValidSignature(signature, for: payload)
    } catch {
      verified = false
    }
    guard verified else {
      return .failure(OverlayProfileError(code: "authorization_invalid", message: "Gate authorization signature did not verify"))
    }

    return .success(
      OverlayValidatedProfile(
        profileId: profileId,
        authorityId: authorityId,
        deviceId: deviceId,
        name: dict["name"] as? String,
        privateKey: privateKey,
        virtualCidr: virtualCidrText,
        gateway: gatewayText,
        interfaceAddress: interfaceText,
        peers: peers,
        mtu: mtu,
        authorizedAtMs: authorizedAtMs,
        expiresAtMs: expiresAtMs
      ))
  }

  static func isValidWireGuardKey(_ text: String) -> Bool {
    if text.count == 44, let decoded = Data(base64Encoded: text), decoded.count == 32 {
      return true
    }
    if text.count == 64, let decoded = Data(hexEncoded: text), decoded.count == 32 {
      return true
    }
    return false
  }

  private static func int64Value(_ value: Any?) -> Int64? {
    guard let value = value, !(value is Bool), let number = value as? NSNumber else { return nil }
    let double = number.doubleValue
    guard double.isFinite, double == double.rounded(), double >= 0,
      double <= 9_007_199_254_740_991
    else { return nil }
    return number.int64Value
  }
}

extension Data {
  init?(hexEncoded text: String) {
    guard text.count % 2 == 0 else { return nil }
    var bytes = [UInt8]()
    bytes.reserveCapacity(text.count / 2)
    var index = text.startIndex
    while index < text.endIndex {
      let next = text.index(index, offsetBy: 2)
      guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
      bytes.append(byte)
      index = next
    }
    self.init(bytes)
  }
}
