import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Shared constants and helpers compiled into both the Runner app and the
/// OverlayTunnelExtension target. Keep this file free of Flutter / UIKit imports.
enum OverlayConstants {
  static let channelName = "vincham/overlay"
  static let appGroupSuite = "group.com.soundtitle.soundtitle"
  static let extensionBundleIdentifier = "com.soundtitle.soundtitle.OverlayTunnel"
  static let keychainService = "com.soundtitle.soundtitle.overlay.profile"

  static let defaultsLastErrorKey = "vincham.overlay.last_error_v1"
  static let defaultsLastStopReasonKey = "vincham.overlay.last_stop_reason_v1"

  static let stateDisconnected = "disconnected"
  static let stateConnecting = "connecting"
  static let stateConnected = "connected"
  static let stateDisconnecting = "disconnecting"
  static let stateError = "error"

  static let allowedStates: Set<String> = [
    stateDisconnected,
    stateConnecting,
    stateConnected,
    stateDisconnecting,
    stateError,
  ]

  /// The Gate control-plane protocol string that must accompany an authorized
  /// profile envelope. Matches `gate_network::PROTOCOL` on the Gate side.
  static let gateProtocol = "vincham.gate-network.v1"

  /// Conservative local boundaries for a Gate-configured virtual pool. The Gate
  /// itself accepts prefixes up to /30; shorter-than-/8 pools are refused here
  /// because they would capture far more than an overlay.
  static let minimumPoolPrefix = 8
  static let maximumPoolPrefix = 30
}

/// A strict IPv4 CIDR parser. Only dotted-quad IPv4 is accepted; IPv6, bare
/// addresses without a prefix, whitespace, and non-decimal octets are rejected.
struct OverlayIPv4CIDR: Equatable {
  let address: UInt32
  let prefix: Int

  init?(_ text: String) {
    let parts = text.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2 else { return nil }
    let addressText = String(parts[0])
    let prefixText = String(parts[1])
    guard let parsedAddress = OverlayIPv4CIDR.parseIPv4(addressText),
      let parsedPrefix = OverlayIPv4CIDR.parsePrefix(prefixText)
    else {
      return nil
    }
    self.address = parsedAddress
    self.prefix = parsedPrefix
  }

  init(address: UInt32, prefix: Int) {
    self.address = address
    self.prefix = prefix
  }

  static func mask(_ prefix: Int) -> UInt32 {
    if prefix <= 0 { return 0 }
    if prefix >= 32 { return UInt32.max }
    return UInt32.max << UInt32(32 - prefix)
  }

  var networkAddress: UInt32 { address & OverlayIPv4CIDR.mask(prefix) }

  var broadcastAddress: UInt32 { networkAddress | ~OverlayIPv4CIDR.mask(prefix) }

  /// True when the stored address is already the network address (no host bits).
  var isCanonicalNetwork: Bool { address == networkAddress }

  func contains(_ ip: UInt32) -> Bool {
    (ip & OverlayIPv4CIDR.mask(prefix)) == networkAddress
  }

  func overlaps(_ other: OverlayIPv4CIDR) -> Bool {
    contains(other.networkAddress) || other.contains(networkAddress)
  }

  /// Fully contained inside `parent` (including equal).
  func isContained(in parent: OverlayIPv4CIDR) -> Bool {
    if prefix < parent.prefix { return false }
    return networkAddress >= parent.networkAddress && broadcastAddress <= parent.broadcastAddress
  }

  /// Gate's CidrConfig reserves network+1 as the gateway and hands out
  /// network+2 ... broadcast-1. Only /30 and larger pools have hosts.
  var hostRange: (first: UInt32, last: UInt32) {
    (networkAddress + 2, broadcastAddress - 1)
  }

  /// Safety check for a virtual pool supplied by a trusted profile: canonical,
  /// bounded prefix, and not overlapping IPv4 reserved / special ranges.
  var isUsableVirtualPool: Bool {
    guard isCanonicalNetwork else { return false }
    guard prefix >= OverlayConstants.minimumPoolPrefix, prefix <= OverlayConstants.maximumPoolPrefix else {
      return false
    }
    // 0.0.0.0/0 is the default route; prefix check already rejects /0, but a
    // pool that would cover 0.0.0.0/8 or 255.255.255.255 is unusable.
    guard address != 0 else { return false }
    guard broadcastAddress != UInt32.max else { return false }
    let reserved: [OverlayIPv4CIDR] = [
      OverlayIPv4CIDR(address: 0x0000_0000, prefix: 8),  // "this network"
      OverlayIPv4CIDR(address: 0x7F00_0000, prefix: 8),  // loopback
      OverlayIPv4CIDR(address: 0xA9FE_0000, prefix: 16),  // link-local
      OverlayIPv4CIDR(address: 0xE000_0000, prefix: 4),  // multicast
    ]
    for range in reserved where overlaps(range) {
      return false
    }
    return true
  }

  static func parseIPv4(_ text: String) -> UInt32? {
    let octets = text.split(separator: ".", omittingEmptySubsequences: false)
    guard octets.count == 4 else { return nil }
    var value: UInt32 = 0
    for octet in octets {
      guard !octet.isEmpty, octet.count <= 3 else { return nil }
      guard octet.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
      if octet.count > 1 && octet.first == "0" { return nil }
      guard let number = UInt32(octet), number <= 255 else { return nil }
      value = (value << 8) | number
    }
    return value
  }

  static func formatIPv4(_ value: UInt32) -> String {
    "\((value >> 24) & 0xFF).\((value >> 16) & 0xFF).\((value >> 8) & 0xFF).\(value & 0xFF)"
  }

  private static func parsePrefix(_ text: String) -> Int? {
    guard !text.isEmpty, text.count <= 2 else { return nil }
    guard text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
    if text.count > 1 && text.first == "0" { return nil }
    guard let value = Int(text), value >= 0, value <= 32 else { return nil }
    return value
  }
}

/// Parsed `host:port` endpoint. `host` keeps IPv6 brackets so it can be
/// recombined with a different port as `"\(host):\(port)"`.
struct OverlayEndpoint: Equatable {
  let host: String
  let port: UInt16

  init?(_ text: String) {
    guard !text.isEmpty, text.count <= 253, !text.contains(where: { $0.isWhitespace || $0 == "/" }) else {
      return nil
    }
    let hostPart: String
    let portText: String
    if text.hasPrefix("[") {
      guard let closing = text.firstIndex(of: "]") else { return nil }
      let inner = String(text[text.index(after: text.startIndex)..<closing])
      let rest = text[text.index(after: closing)...]
      guard rest.hasPrefix(":") else { return nil }
      portText = String(rest.dropFirst())
      guard inner.contains(":"), inner.allSatisfy({ $0.isHexDigit || $0 == ":" || $0 == "." }) else {
        return nil
      }
      hostPart = "[\(inner)]"
    } else {
      let parts = text.split(separator: ":", omittingEmptySubsequences: false)
      guard parts.count == 2 else { return nil }
      let host = String(parts[0])
      portText = String(parts[1])
      guard !host.isEmpty else { return nil }
      if OverlayIPv4CIDR.parseIPv4(host) != nil {
        hostPart = host
      } else {
        guard host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }) else {
          return nil
        }
        hostPart = host
      }
    }
    guard !portText.isEmpty, portText.count <= 5,
      portText.allSatisfy({ $0.isASCII && $0.isNumber }),
      let parsedPort = UInt16(portText), parsedPort > 0
    else {
      return nil
    }
    self.host = hostPart
    self.port = parsedPort
  }

  func withPort(_ newPort: UInt16) -> String {
    "\(host):\(newPort)"
  }
}

struct OverlayProfileError: Error, Equatable {
  let code: String
  let message: String
}

/// Shared App Group channel for the provider to leave a failure record that the
/// app can read without polling private NetworkExtension internals.
enum OverlaySharedState {
  private static var defaults: UserDefaults? {
    UserDefaults(suiteName: OverlayConstants.appGroupSuite)
  }

  static func clearLastError() {
    defaults?.removeObject(forKey: OverlayConstants.defaultsLastErrorKey)
  }

  static func writeLastError(code: String, message: String, attemptId: String?) {
    var record: [String: Any] = ["code": code, "message": message]
    if let attemptId = attemptId, !attemptId.isEmpty {
      record["attemptId"] = attemptId
    }
    defaults?.set(record, forKey: OverlayConstants.defaultsLastErrorKey)
  }

  static func readLastError() -> (code: String, message: String, attemptId: String?)? {
    guard let record = defaults?.dictionary(forKey: OverlayConstants.defaultsLastErrorKey),
      let code = record["code"] as? String,
      let message = record["message"] as? String
    else {
      return nil
    }
    return (code, message, record["attemptId"] as? String)
  }

  static func writeLastStopReason(_ reason: Int) {
    defaults?.set(reason, forKey: OverlayConstants.defaultsLastStopReasonKey)
  }

  static func readLastStopReason() -> Int? {
    defaults?.object(forKey: OverlayConstants.defaultsLastStopReasonKey) as? Int
  }
}

/// Enumerates the device's non-loopback IPv4 interface addresses so a Gate pool
/// that overlaps an existing local network (for example Tailscale on
/// 100.64.0.0/10) is rejected before any VPN configuration is touched.
enum OverlayLocalNetworkScanner {
  static func localIPv4Addresses() -> [UInt32] {
    #if canImport(Darwin)
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let first = head else { return [] }
    defer { freeifaddrs(first) }
    var addresses: [UInt32] = []
    var cursor: UnsafeMutablePointer<ifaddrs>? = first
    while let current = cursor {
      let interface = current.pointee
      cursor = interface.ifa_next
      let flags = Int32(interface.ifa_flags)
      if (flags & IFF_LOOPBACK) != 0 { continue }
      guard let sockaddrPointer = interface.ifa_addr else { continue }
      if sockaddrPointer.pointee.sa_family != sa_family_t(AF_INET) { continue }
      let value = sockaddrPointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer -> UInt32 in
        UInt32(bigEndian: pointer.pointee.sin_addr.s_addr)
      }
      addresses.append(value)
    }
    return addresses
    #else
    return []
    #endif
  }
}

/// Every channel response carries a `state` field with one of the five allowed
/// values. Unknown values collapse to `error` instead of being passed through.
enum OverlayPayload {
  static func state(
    _ state: String,
    ok: Bool,
    code: String? = nil,
    message: String? = nil,
    profileId: String? = nil
  ) -> [String: Any] {
    let safeState = OverlayConstants.allowedStates.contains(state)
      ? state
      : OverlayConstants.stateError
    var payload: [String: Any] = ["state": safeState, "ok": ok]
    if let code = code { payload["code"] = code }
    if let message = message { payload["message"] = message }
    if let profileId = profileId, !profileId.isEmpty { payload["profileId"] = profileId }
    return payload
  }
}
