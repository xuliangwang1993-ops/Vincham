import Foundation
import Testing

@testable import Runner

/// Fixtures are signed with the throwaway test authority private key
/// `0x000102...1f`; its raw Ed25519 public key is `authorityPublicKey` below.
/// The signature domain is `vincham.overlay.route-authorization.v1`; see
/// docs/overlay-ios.md for the exact payload format.
struct OverlayValidationTests {
  private let authorityPublicKey = Data(
    base64Encoded: "A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg=")!
  private let privateKey = "BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc="
  private let peerKey = "V9tLNZ8jrl4Ubk4lEgVnBHIlBjSMFQwUdT0Mkz0E1CE="
  private let peerKey2 = "al0Ju0SOZ3vs3Q8YzbcA+HFcwk4XOPnHXC43i98fmA4="

  // MARK: - Fixtures

  private func defaultPoolJSON() -> Data {
    Data(#"""
    {"protocol":"vincham.gate-network.v1","profileId":"gate-default","authorityId":"gate-1","deviceId":"dev-phone","virtualCidr":"100.64.0.0/10","gateway":"100.64.0.1","interfaceAddress":"100.64.0.2/32","mtu":1280,"peers":[{"publicKey":"V9tLNZ8jrl4Ubk4lEgVnBHIlBjSMFQwUdT0Mkz0E1CE=","allowedIP":"100.64.0.3/32","endpoint":"relay.example:41001","persistentKeepAlive":5}],"authorizedAtMs":1000,"expiresAtMs":4102444800000,"authorization":{"algorithm":"ed25519","signature":"QHCAXfk1ZtXHmA7FtJMo/KyBgDztAB4L2PoNQms/AxzQpDg2DJxAjBlumbLaloQ3Qq3eF38W+47n3973cNoqAg=="},"privateKey":"BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc="}
    """#.utf8)
  }

  private func customPoolJSON() -> Data {
    Data(#"""
    {"protocol":"vincham.gate-network.v1","profileId":"gate-custom","authorityId":"gate-1","deviceId":"dev-phone","virtualCidr":"10.88.0.0/16","gateway":"10.88.0.1","interfaceAddress":"10.88.0.2/32","mtu":1280,"peers":[{"publicKey":"V9tLNZ8jrl4Ubk4lEgVnBHIlBjSMFQwUdT0Mkz0E1CE=","allowedIP":"10.88.0.3/32","endpoint":"10.200.0.2:41001","persistentKeepAlive":5},{"publicKey":"al0Ju0SOZ3vs3Q8YzbcA+HFcwk4XOPnHXC43i98fmA4=","allowedIP":"10.88.0.4/32","endpoint":"10.200.0.2:41002"}],"authorizedAtMs":1000,"expiresAtMs":4102444800000,"authorization":{"algorithm":"ed25519","signature":"QtK3WTew5CmuY3xs99ih1I1WCE9FAKg/3CSsJKYhpSmlx5pr9M00dOCo2IwoMokqZlSQe4512xAPEbxoTZe6CQ=="},"privateKey":"BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc="}
    """#.utf8)
  }

  private func profileDict(_ fixture: Data) -> [String: Any] {
    try! JSONSerialization.jsonObject(with: fixture, options: []) as! [String: Any]
  }

  private func reencode(_ dict: [String: Any]) -> Data {
    try! JSONSerialization.data(withJSONObject: dict, options: [])
  }

  private func validate(
    _ data: Data,
    profileId: String = "gate-default",
    nowMs: Int64 = 2_000,
    local: [UInt32] = [],
    authority: Data? = nil
  ) -> Result<OverlayValidatedProfile, OverlayProfileError> {
    OverlayProfileValidator.validate(
      data,
      expectedProfileId: profileId,
      authorityPublicKey: authority ?? authorityPublicKey,
      nowMs: nowMs,
      localAddresses: local
    )
  }

  // MARK: - Default pool (100.64.0.0/10)

  @Test func acceptsSignedDefaultPoolProfile() throws {
    let profile = try validate(defaultPoolJSON(), profileId: "gate-default").get()
    #expect(profile.virtualCidr == "100.64.0.0/10")
    #expect(profile.gateway == "100.64.0.1")
    #expect(profile.interfaceAddress == "100.64.0.2/32")
    #expect(profile.peers.count == 1)
    #expect(profile.peers[0].allowedIP == "100.64.0.3/32")
    #expect(profile.peers[0].endpoint == "relay.example:41001")
  }

  // MARK: - Custom pool (10.88.0.0/16, as configured and verified on A line)

  @Test func acceptsSignedCustomPoolProfile() throws {
    let profile = try validate(customPoolJSON(), profileId: "gate-custom").get()
    #expect(profile.virtualCidr == "10.88.0.0/16")
    #expect(profile.gateway == "10.88.0.1")
    #expect(profile.interfaceAddress == "10.88.0.2/32")
    #expect(profile.peers.map(\.allowedIP) == ["10.88.0.3/32", "10.88.0.4/32"])
  }

  @Test func rejectsCustomPoolProfileWithWrongPoolHostAddress() {
    var dict = profileDict(customPoolJSON())
    dict["interfaceAddress"] = "100.64.0.2/32"
    #expect(validate(reencode(dict), profileId: "gate-custom").failureCode == "address_out_of_pool")
  }

  @Test func rejectsCustomPoolRouteFromAnotherPool() {
    var dict = profileDict(customPoolJSON())
    dict["peers"] = [[
      "publicKey": peerKey,
      "allowedIP": "100.64.0.3/32",
      "endpoint": "10.200.0.2:41001",
    ]]
    #expect(validate(reencode(dict), profileId: "gate-custom").failureCode == "route_out_of_pool")
  }

  @Test func rejectsCustomPoolOverlappingLocalInterface() {
    // 10.88.0.0/16 must be rejected when a local interface sits inside it.
    let local = OverlayIPv4CIDR.parseIPv4("10.88.5.7")!
    #expect(
      validate(customPoolJSON(), profileId: "gate-custom", local: [local]).failureCode
        == "cidr_conflict")
    // Default pool colliding with a Tailscale-style 100.x address.
    let tailscale = OverlayIPv4CIDR.parseIPv4("100.122.11.13")!
    #expect(
      validate(defaultPoolJSON(), profileId: "gate-default", local: [tailscale]).failureCode
        == "cidr_conflict")
  }

  @Test func rejectsInvalidVirtualPool() {
    for pool in ["0.0.0.0/0", "10.88.0.0/31", "10.0.0.0/7", "10.88.0.5/16", "127.0.0.0/8", "224.0.0.0/4"] {
      var dict = profileDict(customPoolJSON())
      dict["virtualCidr"] = pool
      let code = validate(reencode(dict), profileId: "gate-custom", local: []).failureCode
      #expect(code == "cidr_invalid" || code == "gateway_mismatch", "unexpected \(String(describing: code)) for \(pool)")
    }
  }

  @Test func rejectsMissingVirtualPoolOrGateway() {
    var noPool = profileDict(customPoolJSON())
    noPool.removeValue(forKey: "virtualCidr")
    #expect(validate(reencode(noPool), profileId: "gate-custom").failureCode == "cidr_missing")

    var wrongGateway = profileDict(customPoolJSON())
    wrongGateway["gateway"] = "10.88.0.254"
    #expect(validate(reencode(wrongGateway), profileId: "gate-custom").failureCode == "gateway_mismatch")
  }

  // MARK: - Exact peer routes only

  @Test func rejectsDefaultAndSubnetPeerRoutes() {
    for route in ["0.0.0.0/0", "10.88.0.0/16", "10.88.0.0/24", "100.64.0.0/10"] {
      var dict = profileDict(customPoolJSON())
      dict["peers"] = [[
        "publicKey": peerKey,
        "allowedIP": route,
        "endpoint": "10.200.0.2:41001",
      ]]
      let code = validate(reencode(dict), profileId: "gate-custom").failureCode
      #expect(code == "route_not_exact" || code == "route_out_of_pool", "unexpected \(String(describing: code)) for \(route)")
    }
  }

  @Test func rejectsPeerRouteOutsidePoolAndDuplicateRoutes() {
    var outside = profileDict(customPoolJSON())
    outside["peers"] = [[
      "publicKey": peerKey,
      "allowedIP": "10.89.0.3/32",
      "endpoint": "10.200.0.2:41001",
    ]]
    #expect(validate(reencode(outside), profileId: "gate-custom").failureCode == "route_out_of_pool")

    var selfRoute = profileDict(customPoolJSON())
    selfRoute["peers"] = [[
      "publicKey": peerKey,
      "allowedIP": "10.88.0.2/32",
      "endpoint": "10.200.0.2:41001",
    ]]
    #expect(validate(reencode(selfRoute), profileId: "gate-custom").failureCode == "route_out_of_pool")

    var duplicateRoute = profileDict(customPoolJSON())
    duplicateRoute["peers"] = [
      ["publicKey": peerKey, "allowedIP": "10.88.0.3/32", "endpoint": "10.200.0.2:41001"],
      ["publicKey": peerKey2, "allowedIP": "10.88.0.3/32", "endpoint": "10.200.0.2:41002"],
    ]
    #expect(validate(reencode(duplicateRoute), profileId: "gate-custom").failureCode == "route_duplicate")
  }

  // MARK: - Authorization checks

  @Test func rejectsMissingOrUntrustedAuthorityKey() {
    #expect(validate(defaultPoolJSON()).failureCode == nil)
    let noKey = OverlayProfileValidator.validate(
      defaultPoolJSON(),
      expectedProfileId: "gate-default",
      authorityPublicKey: nil,
      nowMs: 2_000,
      localAddresses: []
    )
    #expect(noKey.failureCode == "authorization_key_missing")
    let wrongKey = Data(repeating: 7, count: 32)
    #expect(validate(defaultPoolJSON(), authority: wrongKey).failureCode == "authorization_invalid")
  }

  @Test func rejectsTamperedProfileFields() {
    let tamperCases: [(String, Any)] = [
      ("virtualCidr", "10.88.0.0/16"),
      ("interfaceAddress", "100.64.0.9/32"),
      ("expiresAtMs", 4102444800001),
      ("authorityId", "gate-2"),
    ]
    for (field, value) in tamperCases {
      var dict = profileDict(defaultPoolJSON())
      dict[field] = value
      let code = validate(reencode(dict)).failureCode
      #expect(code != nil, "tampering \(field) must fail")
    }
    var tamperedPeer = profileDict(defaultPoolJSON())
    tamperedPeer["peers"] = [[
      "publicKey": peerKey, "allowedIP": "100.64.0.4/32", "endpoint": "relay.example:41001",
    ]]
    #expect(validate(reencode(tamperedPeer)).failureCode == "authorization_invalid")
  }

  @Test func rejectsMissingOrExpiredAuthorization() {
    var missing = profileDict(defaultPoolJSON())
    missing.removeValue(forKey: "authorization")
    #expect(validate(reencode(missing)).failureCode == "authorization_missing")

    #expect(validate(defaultPoolJSON(), nowMs: 999).failureCode == "authorization_not_yet_valid")
    #expect(validate(defaultPoolJSON(), nowMs: 4_102_444_800_001).failureCode == "authorization_expired")
  }

  @Test func rejectsWrongProtocolOrProfileId() {
    var wrongProtocol = profileDict(defaultPoolJSON())
    wrongProtocol["protocol"] = "vincham.gate-network.v0"
    #expect(validate(reencode(wrongProtocol)).failureCode == "protocol_unsupported")
    #expect(validate(defaultPoolJSON(), profileId: "gate-2").failureCode == "profile_mismatch")
  }

  @Test func rejectsDNSOverride() {
    var dict = profileDict(defaultPoolJSON())
    dict["dns"] = ["1.1.1.1"]
    #expect(validate(reencode(dict)).failureCode == "dns_not_supported")
    var emptyDNS = profileDict(defaultPoolJSON())
    emptyDNS["dns"] = [String]()
    #expect(validate(reencode(emptyDNS)).failureCode == nil)
  }

  @Test func rejectsInvalidProfileId() {
    for candidate in ["", "gate/1", "gate 1", String(repeating: "a", count: 129)] {
      #expect(!OverlayProfileValidator.isValidProfileId(candidate))
    }
    #expect(OverlayProfileValidator.isValidProfileId("gate-1_a.b"))
  }

  // MARK: - Shared helpers

  @Test func payloadStateIsRestricted() {
    let payload = OverlayPayload.state("made-up-state", ok: true)
    #expect(payload["state"] as? String == "error")
    for state in [
      "disconnected", "connecting", "connected", "disconnecting", "error",
    ] {
      #expect(OverlayPayload.state(state, ok: true)["state"] as? String == state)
    }
  }

  @Test func endpointParserHandlesFormats() {
    #expect(OverlayEndpoint("vpn.example.com:51820")?.port == 51820)
    #expect(OverlayEndpoint("100.64.0.1:51820")?.host == "100.64.0.1")
    #expect(OverlayEndpoint("[2001:db8::1]:51820")?.host == "[2001:db8::1]")
    #expect(OverlayEndpoint("vpn.example.com") == nil)
    #expect(OverlayEndpoint("vpn.example.com:0") == nil)
    #expect(OverlayEndpoint("vpn example.com:51820") == nil)
  }
}

private extension Result where Failure == OverlayProfileError {
  var failureCode: String? {
    if case .failure(let error) = self { return error.code }
    return nil
  }
}
