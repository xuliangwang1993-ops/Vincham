import Foundation
import Network

#if canImport(WireGuardKit)
import WireGuardKit
#endif

/// Converts an already validated profile into a WireGuardKit tunnel configuration.
/// If WireGuardKit is not linked into the target, the build still succeeds but
/// every connect attempt fails closed with `wireguardkit_unavailable`; it never
/// pretends a tunnel exists.
enum OverlayTunnelConfigurationBuilder {
  static var isWireGuardKitAvailable: Bool {
    #if canImport(WireGuardKit)
    return true
    #else
    return false
    #endif
  }

  #if canImport(WireGuardKit)
  static func build(
    from profile: OverlayValidatedProfile
  ) -> Result<TunnelConfiguration, OverlayProfileError> {
    guard let privateKey = PrivateKey(base64Key: profile.privateKey)
      ?? PrivateKey(hexKey: profile.privateKey)
    else {
      return .failure(OverlayProfileError(code: "profile_invalid", message: "privateKey could not be parsed"))
    }
    var interface = InterfaceConfiguration(privateKey: privateKey)
    guard let interfaceRange = IPAddressRange(from: profile.interfaceAddress) else {
      return .failure(OverlayProfileError(code: "profile_invalid", message: "interfaceAddress could not be parsed"))
    }
    interface.addresses.append(interfaceRange)
    interface.mtu = profile.mtu
    // Minimal routing: leave interface.dns empty so the device-wide resolver is
    // never captured. Validator already rejects non-empty dns.

    guard let pool = OverlayIPv4CIDR(profile.virtualCidr) else {
      return .failure(OverlayProfileError(code: "cidr_invalid", message: "validated virtualCidr could not be parsed"))
    }
    let hostRange = pool.hostRange

    var peerConfigurations: [PeerConfiguration] = []
    var seenRoutes = Set<UInt32>()
    for authorized in profile.peers {
      guard let peerPublicKey = PublicKey(base64Key: authorized.publicKey)
        ?? PublicKey(hexKey: authorized.publicKey)
      else {
        return .failure(OverlayProfileError(code: "profile_invalid", message: "peer publicKey could not be parsed"))
      }
      var peer = PeerConfiguration(publicKey: peerPublicKey)
      guard let endpoint = Endpoint(from: authorized.endpoint) else {
        return .failure(OverlayProfileError(code: "profile_invalid", message: "peer endpoint could not be parsed"))
      }
      peer.endpoint = endpoint
      guard let range = IPAddressRange(from: authorized.allowedIP),
        let parsed = OverlayIPv4CIDR("\(range.address)/\(range.networkPrefixLength)"),
        parsed.prefix == 32, parsed.address == parsed.networkAddress,
        parsed.address >= hostRange.first, parsed.address <= hostRange.last,
        seenRoutes.insert(parsed.address).inserted
      else {
        return .failure(
          OverlayProfileError(
            code: "route_not_minimal",
            message: "peer allowedIP must be an exact /32 inside the authorized virtualCidr"
          ))
      }
      peer.allowedIPs = [range]
      if let keepAlive = authorized.persistentKeepAlive {
        peer.persistentKeepAlive = keepAlive
      }
      peerConfigurations.append(peer)
    }
    guard !peerConfigurations.isEmpty else {
      return .failure(OverlayProfileError(code: "peers_missing", message: "no authorized peers"))
    }

    let configuration = TunnelConfiguration(
      name: profile.name ?? profile.profileId,
      interface: interface,
      peers: peerConfigurations
    )
    return .success(configuration)
  }
  #endif
}
