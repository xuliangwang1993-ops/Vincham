import CryptoKit
import Foundation
import Testing

@testable import Runner

/// Tests for the native provisioning helpers: Gate envelope parsing (A-line
/// response shape), auth message bytes (matching Rust `auth_message`), local
/// private key merge, trust-anchor pinning rules, bootstrap parsing, expiry
/// and revocation decisions. Network/Keychain side effects are not exercised
/// here (no simulator on this host).
struct OverlayProvisioningTests {
  private let authorityPublicKey = Data(
    base64Encoded: "A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg=")!
  private let authoritySeed = Data((0..<32).map { UInt8($0) })

  // MARK: - A-line envelope parsing

  @Test func parsesSuccessfulGateEnvelope() throws {
    let body = Data(#"{"ok":true,"protocol":"vincham.gate-network.v1","result":{"profile":{"profileId":"gate-custom"}}}"#.utf8)
    let parsed = try OverlayGateClient.parseEnvelope(body, httpStatusCode: 200).get()
    let dict = parsed as? [String: Any]
    #expect(dict?["profile"] != nil)
  }

  @Test func parsesGateFailureReasonAndMessage() {
    let body = Data(#"{"ok":false,"protocol":"vincham.gate-network.v1","reason":"device_revoked","message":"device is revoked"}"#.utf8)
    let result = OverlayGateClient.parseEnvelope(body, httpStatusCode: 200)
    if case .failure(let error) = result {
      #expect(error.code == "device_revoked")
      #expect(error.message == "device is revoked")
    } else {
      Issue.record("expected failure")
    }
  }

  @Test func rejectsNon200AndMalformedGateResponses() {
    if case .failure(let e) = OverlayGateClient.parseEnvelope(Data(), httpStatusCode: 500) {
      #expect(e.code == "gate_http_500")
    } else {
      Issue.record("expected HTTP failure")
    }
    if case .failure(let e) = OverlayGateClient.parseEnvelope(Data("not json".utf8), httpStatusCode: 200) {
      #expect(e.code == "gate_invalid_response")
    } else {
      Issue.record("expected invalid JSON failure")
    }
    if case .failure(let e) = OverlayGateClient.parseEnvelope(Data("{}".utf8), httpStatusCode: 200) {
      #expect(e.code == "gate_invalid_response")
    } else {
      Issue.record("expected missing ok failure")
    }
  }

  @Test func gateUrlValidation() {
    #expect(OverlayGateClient.isValidGateUrl("http://127.0.0.1:8766"))
    #expect(OverlayGateClient.isValidGateUrl("http://10.200.0.1:8766"))
    #expect(OverlayGateClient.isValidGateUrl("http://gate.local:8766"))
    #expect(OverlayGateClient.isValidGateUrl("https://gate.example/port"))
    #expect(!OverlayGateClient.isValidGateUrl("http://gate.example/port"))
    #expect(!OverlayGateClient.isValidGateUrl("ftp://gate.example"))
    #expect(!OverlayGateClient.isValidGateUrl("not a url"))
    #expect(!OverlayGateClient.isValidGateUrl(""))
  }

  // MARK: - Auth message matches A-line `auth_message`

  @Test func authMessageMatchesRustFormat() {
    let message = OverlayProvisioningSupport.authMessage(deviceId: "dev-abc", nonce: "nonce-1")
    #expect(String(data: message, encoding: .utf8) == "vincham.gate-network.auth.v1\ndev-abc\nnonce-1")
  }

  // MARK: - Local WireGuard private key merge / gate response cannot inject

  @Test func mergeReplacesAnyKeyFromGateWithLocalKey() {
    let gateProfile: [String: Any] = ["profileId": "gate-custom", "privateKey": "attacker-supplied-key"]
    let merged = OverlayProvisioningSupport.mergeLocalPrivateKey(
      signedProfile: gateProfile, localPrivateKey: "LOCAL-KEY")
    #expect(merged["privateKey"] as? String == "LOCAL-KEY")
    let stripped = OverlayProvisioningSupport.stripPrivateKey(merged)
    #expect(stripped["privateKey"] == nil)
  }

  // MARK: - Trust anchor is independent from the profile envelope

  @Test func responseAuthorityMustMatchPinnedKey() {
    let pinnedB64 = authorityPublicKey.base64EncodedString()
    #expect(OverlayProvisioningSupport.responseAuthorityMatches(responseKeyBase64: pinnedB64, pinnedKey: authorityPublicKey))
    #expect(OverlayProvisioningSupport.responseAuthorityMatches(responseKeyBase64: nil, pinnedKey: authorityPublicKey))
    let other = Data(repeating: 9, count: 32).base64EncodedString()
    #expect(!OverlayProvisioningSupport.responseAuthorityMatches(responseKeyBase64: other, pinnedKey: authorityPublicKey))
  }

  @Test func profileCarryingOwnAuthorityKeyIsRejected() throws {
    let signedFixture = Data(#"""
    {"protocol":"vincham.gate-network.v1","profileId":"gate-default","authorityId":"gate-1","deviceId":"dev-phone","virtualCidr":"100.64.0.0/10","gateway":"100.64.0.1","interfaceAddress":"100.64.0.2/32","mtu":1280,"peers":[{"publicKey":"V9tLNZ8jrl4Ubk4lEgVnBHIlBjSMFQwUdT0Mkz0E1CE=","allowedIP":"100.64.0.3/32","endpoint":"relay.example:41001","persistentKeepAlive":5}],"authorizedAtMs":1000,"expiresAtMs":4102444800000,"authorization":{"algorithm":"ed25519","signature":"QHCAXfk1ZtXHmA7FtJMo/KyBgDztAB4L2PoNQms/AxzQpDg2DJxAjBlumbLaloQ3Qq3eF38W+47n3973cNoqAg=="},"privateKey":"BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc="}
    """#.utf8)
    var dict = try JSONSerialization.jsonObject(with: signedFixture) as! [String: Any]
    dict["authorityPublicKey"] = authorityPublicKey.base64EncodedString()
    let data = try JSONSerialization.data(withJSONObject: dict)
    let result = OverlayProfileValidator.validate(
      data, expectedProfileId: "gate-default", authorityPublicKey: authorityPublicKey,
      nowMs: 2_000, localAddresses: [])
    #expect(result.failureCode == "profile_untrusted_authority")
  }

  // MARK: - Device identity crypto

  @Test func generatedIdentityIsSelfConsistent() throws {
    let identity = try #require(OverlayIdentityCrypto.generateIdentity())
    #expect(OverlayIdentityCrypto.identityMatchesPublicKey(identity))
    #expect(OverlayIdentityCrypto.wireGuardKeyPairMatches(identity))
    #expect(Data(base64Encoded: identity.identitySecretB64)?.count == 32)
    #expect(Data(base64Encoded: identity.wireguardPrivateB64)?.count == 32)
    #expect(identity.identitySecretB64 != identity.identityPublicB64)
  }

  @Test func generatedIdentityMatchesSeededEd25519() throws {
    // The editing key format: CryptoKit Curve25519.Signing with the 32-byte
    // seed must match Rust ed25519-dalek's SigningKey::from_bytes(seed).
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: authoritySeed)
    let identity = OverlayDeviceIdentity(
      identitySecretB64: authoritySeed.base64EncodedString(),
      identityPublicB64: key.publicKey.rawRepresentation.base64EncodedString(),
      wireguardPrivateB64: "BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc=",
      wireguardPublicB64: "V9tLNZ8jrl4Ubk4lEgVnBHIlBjSMFQwUdT0Mkz0E1CE="
    )
    #expect(OverlayIdentityCrypto.identityMatchesPublicKey(identity))
    let signature = try #require(
      OverlayIdentityCrypto.signAuth(identity: identity, deviceId: "dev-phone", nonce: "nonce"))
    let sigData = try #require(Data(base64Encoded: signature))
    let message = OverlayProvisioningSupport.authMessage(deviceId: "dev-phone", nonce: "nonce")
    #expect(key.publicKey.isValidSignature(sigData, for: message))
    // Same vector produced by Rust/Python ed25519 (seed 0x000102...1f).
    #expect(signature == "ToP3nBhh5po/svgiZ+voLTtTQ8FOyjilx+KvmjnW1uyC7gVR/yZVVGjUX50hDxBdbLVOylo6y9jo05JBrxMoAQ==")
  }

  @Test func twoGeneratedIdentitiesAreDistinct() throws {
    let a = try #require(OverlayIdentityCrypto.generateIdentity())
    let b = try #require(OverlayIdentityCrypto.generateIdentity())
    #expect(a.wireguardPrivateB64 != b.wireguardPrivateB64)
    #expect(a.wireguardPublicB64 != b.wireguardPublicB64)
    #expect(a.identitySecretB64 != b.identitySecretB64)
  }

  // MARK: - Bootstrap parsing

  @Test func parsesBootstrapObjectAndProfilesMap() throws {
    let object = Data(#"""
    {"profileId":"gate-custom","gateUrl":"http://127.0.0.1:8766","authorityPublicKey":"A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg=","enrollmentToken":"tok-123","displayName":"Martin Phone","kind":"phone"}
    """#.utf8)
    let parsed = try OverlayBootstrapParser.parse(object, expectedProfileId: "gate-custom").get()
    #expect(parsed.bootstrap.gateUrl == "http://127.0.0.1:8766")
    #expect(parsed.bootstrap.enrollmentToken == "tok-123")
    #expect(parsed.bootstrap.authorityPublicKey == authorityPublicKey)

    let wrapped = Data(#"""
    {"profiles":{"gate-custom":{"profileId":"gate-custom","gateUrl":"https://gate.example","authorityPublicKey":"A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg=","displayName":"Phone"}}}
    """#.utf8)
    let wrappedResult = try OverlayBootstrapParser.parse(wrapped, expectedProfileId: "gate-custom").get()
    #expect(wrappedResult.bootstrap.enrollmentToken == nil)
    #expect(wrappedResult.bootstrap.kind == "phone")
  }

  @Test func bootstrapFailuresAreExplicit() {
    let missing = Data(#"{"profiles":{}}"#.utf8)
    #expect(OverlayBootstrapParser.parse(missing, expectedProfileId: "gate-custom").failureCode == "bootstrap_missing")
    let badUrl = Data(#"{"profileId":"gate-custom","gateUrl":"ftp://x","authorityPublicKey":"A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg=","displayName":"P"}"#.utf8)
    #expect(OverlayBootstrapParser.parse(badUrl, expectedProfileId: "gate-custom").failureCode == "gate_url_invalid")
    let badKey = Data(#"{"profileId":"gate-custom","gateUrl":"http://x","authorityPublicKey":"short","displayName":"P"}"#.utf8)
    #expect(OverlayBootstrapParser.parse(badKey, expectedProfileId: "gate-custom").failureCode == "authorization_key_missing")
    let mismatch = Data(#"{"profileId":"other","gateUrl":"http://x","authorityPublicKey":"A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg=","displayName":"P"}"#.utf8)
    #expect(OverlayBootstrapParser.parse(mismatch, expectedProfileId: "gate-custom").failureCode == "bootstrap_mismatch")
    let badKind = Data(#"{"profileId":"gate-custom","gateUrl":"http://x","authorityPublicKey":"A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg=","displayName":"P","kind":"router"}"#.utf8)
    #expect(OverlayBootstrapParser.parse(badKind, expectedProfileId: "gate-custom").failureCode == "bootstrap_invalid")
  }

  // MARK: - Expiry and revocation decisions

  @Test func authorizationWindowStates() {
    #expect(OverlayProvisioningSupport.authorizationState(nowMs: 1000, authorizedAtMs: 1000, expiresAtMs: 2000) == .valid)
    #expect(OverlayProvisioningSupport.authorizationState(nowMs: 2000, authorizedAtMs: 1000, expiresAtMs: 2000) == .valid)
    #expect(OverlayProvisioningSupport.authorizationState(nowMs: 2001, authorizedAtMs: 1000, expiresAtMs: 2000) == .expired)
    #expect(OverlayProvisioningSupport.authorizationState(nowMs: 999, authorizedAtMs: 1000, expiresAtMs: 2000) == .notYetValid)
  }

  @Test func expiryTimerDelayAndTrigger() {
    #expect(OverlayTunnelLifecycle.expiryDelayMilliseconds(nowMs: 1000, expiresAtMs: 5000) == 4000)
    #expect(OverlayTunnelLifecycle.expiryDelayMilliseconds(nowMs: 5001, expiresAtMs: 5000) == 0)
    #expect(!OverlayTunnelLifecycle.shouldExpire(nowMs: 4999, expiresAtMs: 5000))
    #expect(OverlayTunnelLifecycle.shouldExpire(nowMs: 5000, expiresAtMs: 5000))
    #expect(OverlayTunnelLifecycle.shouldExpire(nowMs: 5001, expiresAtMs: 5000))
  }

  @Test func authorizedDeviceListKeepsUnknownValuesNull() {
    // Only list_acls available: no discover entry -> ip / sshPort / online null;
    // aclIds known from the active ACL.
    let acls: [[String: Any]] = [[
      "acl_id": "acl-1", "from_device_id": "dev-phone", "to_device_id": "dev-server",
      "service": "ssh", "revoked": false, "expired": false,
    ]]
    let fromAclOnly = OverlayAuthorizedDeviceList.build(discover: nil, acls: acls, ownDeviceId: "dev-phone")
    #expect(fromAclOnly.count == 1)
    #expect(fromAclOnly[0]["deviceId"] as? String == "dev-server")
    #expect(fromAclOnly[0]["ip"] is NSNull)
    #expect(fromAclOnly[0]["sshPort"] is NSNull)
    #expect(fromAclOnly[0]["online"] is NSNull)
    #expect(fromAclOnly[0]["display"] is NSNull)
    #expect(fromAclOnly[0]["aclIds"] as? [String] == ["acl-1"])

    // discover adds display / ip / online / sshPort.
    let discover: [[String: Any]] = [[
      "device_id": "dev-server", "display_name": "linux-server", "virtual_ip": "10.88.0.3",
      "online": true, "services": [["name": "ssh-22", "protocol": "ssh", "port": 22]],
    ]]
    let full = OverlayAuthorizedDeviceList.build(discover: discover, acls: acls, ownDeviceId: "dev-phone")
    #expect(full[0]["display"] as? String == "linux-server")
    #expect(full[0]["ip"] as? String == "10.88.0.3")
    #expect(full[0]["online"] as? Bool == true)
    #expect(full[0]["sshPort"] as? Int == 22)
    #expect(full[0]["aclIds"] as? [String] == ["acl-1"])
    #expect(full[0]["displayName"] as? String == "linux-server")
    #expect(full[0]["virtualIp"] as? String == "10.88.0.3")
    #expect(full[0]["allowsSsh"] as? Bool == true)

    // Revoked/expired ACLs do not authorize a device; own device never listed.
    let inactive: [[String: Any]] = [
      ["acl_id": "a1", "to_device_id": "dev-revoked", "revoked": true],
      ["acl_id": "a2", "to_device_id": "dev-expired", "expired": true],
      ["acl_id": "a3", "to_device_id": "dev-phone", "revoked": false, "expired": false],
    ]
    let none = OverlayAuthorizedDeviceList.build(discover: nil, acls: inactive, ownDeviceId: "dev-phone")
    #expect(none.isEmpty)

    // list_acls unavailable (nil): aclIds is null, not an empty claim.
    let unknownAcls = OverlayAuthorizedDeviceList.build(discover: discover, acls: nil, ownDeviceId: "dev-phone")
    #expect(unknownAcls.count == 1)
    #expect(unknownAcls[0]["aclIds"] is NSNull)
    #expect(unknownAcls[0]["allowsSsh"] as? Bool == true)  // ssh service discovered

    // No sources at all: every unknown value is null.
    let nothing = OverlayAuthorizedDeviceList.build(discover: nil, acls: nil, ownDeviceId: "dev-phone")
    #expect(nothing.isEmpty)
  }

  @Test func fullDeviceListIncludesOwnDeviceMarkedCurrent() {
    let acls: [[String: Any]] = [[
      "acl_id": "acl-1", "from_device_id": "dev-phone", "to_device_id": "dev-server",
      "service": "ssh", "revoked": false, "expired": false,
    ]]
    let presence: [String: Any] = [
      "device_id": "dev-phone", "virtual_ip": "10.88.0.2", "online": true, "revoked": false,
    ]
    let devices = OverlayAuthorizedDeviceList.build(
      discover: nil, acls: acls, ownDeviceId: "dev-phone", ownPresence: presence,
      ownProfile: nil, ownDisplayName: "test-phone")
    #expect(devices.count == 2)
    #expect(devices[0]["deviceId"] as? String == "dev-phone")
    #expect(devices[0]["isCurrentDevice"] as? Bool == true)
    #expect(devices[0]["ip"] as? String == "10.88.0.2")
    #expect(devices[0]["online"] as? Bool == true)
    #expect(devices[0]["display"] as? String == "test-phone")
    #expect(devices[0]["aclIds"] is NSNull)
    #expect(devices[1]["deviceId"] as? String == "dev-server")
    #expect(devices[1]["isCurrentDevice"] as? Bool == false)
  }

  @Test func revokeCurrentProfileOnlyAcceptsOwnInstalledDevice() {
    #expect(OverlayProvisioningSupport.isOwnDevice(installedDeviceId: "dev-phone", requestedDeviceId: "dev-phone"))
    #expect(!OverlayProvisioningSupport.isOwnDevice(installedDeviceId: "dev-phone", requestedDeviceId: "dev-server"))
    #expect(!OverlayProvisioningSupport.isOwnDevice(installedDeviceId: "", requestedDeviceId: "dev-phone"))
  }

  @Test func revocationReasonsStopTunnelAndTransportErrorsRetry() {
    for code in [
      "device_revoked", "route_authorization_denied", "route_authorization_expired",
      "permission_denied", "gate_closed", "not_found",
    ] {
      #expect(OverlayTunnelLifecycle.shouldStopAfterVerifyFailure(code: code), "\(code) should stop")
    }
    for code in ["gate_unreachable", "gate_http_503", "gate_timeout", "session_expired", "heartbeat_expired"] {
      #expect(!OverlayTunnelLifecycle.shouldStopAfterVerifyFailure(code: code), "\(code) should not stop")
    }
  }
}

private extension Result where Failure == OverlayProfileError {
  var failureCode: String? {
    if case .failure(let error) = self { return error.code }
    return nil
  }
}
