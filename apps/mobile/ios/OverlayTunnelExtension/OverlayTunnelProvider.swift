import Foundation
import NetworkExtension
import os.log

#if canImport(WireGuardKit)
import WireGuardKit
#endif

/// NEPacketTunnelProvider for the Vincham Overlay. The extension never receives
/// key material over the provider configuration: it only receives `profileId`
/// and reads the protected profile from the shared Keychain access group.
/// Every failure path reports a real error back to the system and records the
/// reason for the app; it never reports a tunnel as started unless the
/// WireGuardKit adapter actually started.
final class OverlayTunnelProvider: NEPacketTunnelProvider {
  private static let log = OSLog(subsystem: "com.soundtitle.soundtitle.overlay", category: "tunnel")

  #if canImport(WireGuardKit)
  private lazy var adapter: WireGuardAdapter = {
    return WireGuardAdapter(with: self) { level, message in
      let type: OSLogType = (level == .error) ? .error : .debug
      os_log("%{public}@", log: OverlayTunnelProvider.log, type: type, message)
    }
  }()
  #endif

  private var started = false
  private var expiresAtMs: Int64 = 0
  private var expiryTimer: DispatchSourceTimer?
  private var verifyTimer: DispatchSourceTimer?
  private var lastAcceptedProfileId: String?
  private var lastGateUrl: String?

  override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
    let attemptId = options?["attemptId"] as? String
    guard let tunnelProtocol = protocolConfiguration as? NETunnelProviderProtocol,
      let providerConfig = tunnelProtocol.providerConfiguration,
      let profileId = providerConfig["profileId"] as? String,
      OverlayProfileValidator.isValidProfileId(profileId)
    else {
      failStart(code: "provider_configuration_invalid", message: "saved protocol config has no valid profileId",
                attemptId: attemptId, completionHandler: completionHandler)
      return
    }

    let profileResult = OverlayProfileStore.loadProfileData(profileId: profileId)
    let data: Data
    switch profileResult {
    case .success(let value):
      data = value
    case .failure(let error):
      failStart(code: error.code, message: error.message, attemptId: attemptId, completionHandler: completionHandler)
      return
    }

    let authorityKey: Data
    switch OverlayProfileStore.loadAuthorityPublicKey(profileId: profileId) {
    case .success(let value):
      authorityKey = value
    case .failure(let error):
      failStart(code: error.code, message: error.message, attemptId: attemptId, completionHandler: completionHandler)
      return
    }

    let validated: OverlayValidatedProfile
    switch OverlayProfileValidator.validate(
      data,
      expectedProfileId: profileId,
      authorityPublicKey: authorityKey,
      nowMs: Int64(Date().timeIntervalSince1970 * 1000),
      localAddresses: OverlayLocalNetworkScanner.localIPv4Addresses()
    ) {
    case .success(let value):
      validated = value
    case .failure(let error):
      failStart(code: error.code, message: error.message, attemptId: attemptId, completionHandler: completionHandler)
      return
    }

    // Authorization lifetime: expire the tunnel locally at expiresAtMs even if
    // Gate is unreachable. The profile was validated against nowMs above, so
    // expiresAtMs is strictly in the future.
    let startNowMs = OverlayProvisioningSupport.nowMs()
    let remaining = OverlayTunnelLifecycle.expiryDelayMilliseconds(
      nowMs: startNowMs, expiresAtMs: validated.expiresAtMs)
    if OverlayTunnelLifecycle.shouldExpire(
      nowMs: startNowMs, expiresAtMs: validated.expiresAtMs)
    {
      failStart(code: "authorization_expired", message: "Gate authorization expired before start",
                attemptId: attemptId, completionHandler: completionHandler)
      return
    }

    #if canImport(WireGuardKit)
    guard OverlayTunnelConfigurationBuilder.isWireGuardKitAvailable else {
      failStart(code: "wireguardkit_unavailable", message: "WireGuardKit is not linked into this target",
                attemptId: attemptId, completionHandler: completionHandler)
      return
    }
    let configuration: TunnelConfiguration
    switch OverlayTunnelConfigurationBuilder.build(from: validated) {
    case .success(let value):
      configuration = value
    case .failure(let error):
      failStart(code: error.code, message: error.message, attemptId: attemptId, completionHandler: completionHandler)
      return
    }

    adapter.start(tunnelConfiguration: configuration) { [weak self] adapterError in
      guard let self = self else {
        completionHandler(
          NSError(domain: "com.soundtitle.soundtitle.overlay", code: 1,
                  userInfo: [NSLocalizedDescriptionKey: "tunnel provider deallocated during start"])
        )
        return
      }
      if let adapterError = adapterError {
        let code = Self.code(for: adapterError)
        let message = Self.message(for: adapterError)
        self.failStart(code: code, message: message, attemptId: attemptId, completionHandler: completionHandler)
        return
      }
      self.started = true
      self.expiresAtMs = validated.expiresAtMs
      self.lastAcceptedProfileId = profileId
      if case .success(let bootstrap) = OverlayBootstrapStore.loadBootstrap(profileId: profileId) {
        self.lastGateUrl = bootstrap.gateUrl
      }
      self.scheduleExpiryTimer(delayMs: remaining)
      self.scheduleVerifyTimer()
      os_log("WireGuard adapter started (interface %{public}@), authorization expires in %{public}lld ms",
             log: OverlayTunnelProvider.log, type: .info, self.adapter.interfaceName ?? "unknown", remaining)
      completionHandler(nil)
    }
    #else
    failStart(code: "wireguardkit_unavailable", message: "WireGuardKit is not linked into this target",
              attemptId: attemptId, completionHandler: completionHandler)
    #endif
  }

  override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
    os_log("stopTunnel reason=%{public}ld", log: OverlayTunnelProvider.log, type: .info, reason.rawValue)
    expiryTimer?.cancel()
    expiryTimer = nil
    verifyTimer?.cancel()
    verifyTimer = nil
    OverlaySharedState.writeLastStopReason(reason.rawValue)
    #if canImport(WireGuardKit)
    if started {
      adapter.stop { error in
        if let error = error {
          os_log("adapter.stop failed: %{public}@", log: OverlayTunnelProvider.log, type: .error,
                 String(describing: error))
        }
        self.started = false
        completionHandler()
      }
      return
    }
    #endif
    started = false
    completionHandler()
  }

  override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)? = nil) {
    guard let completionHandler = completionHandler else { return }
    // Only a fixed diagnostic query is answered; no configuration is exposed.
    if let text = String(data: messageData, encoding: .utf8), text == "overlay.diagnostics.v1" {
      let payload: [String: Any] = [
        "started": started,
        "wireGuardKitAvailable": OverlayTunnelConfigurationBuilder.isWireGuardKitAvailable,
        "stopReason": OverlaySharedState.readLastStopReason() ?? -1,
      ]
      completionHandler(try? JSONSerialization.data(withJSONObject: payload, options: []))
      return
    }
    completionHandler(nil)
  }

  private func scheduleExpiryTimer(delayMs: Int64) {
    expiryTimer?.cancel()
    let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
    let cappedDelay = max(1, min(delayMs, Int64(Int32.max)))
    timer.schedule(deadline: .now() + .milliseconds(Int(cappedDelay)))
    timer.setEventHandler { [weak self] in
      self?.expireTunnel(reason: "authorization_expired")
    }
    timer.resume()
    expiryTimer = timer
  }

  private func scheduleVerifyTimer() {
    verifyTimer?.cancel()
    let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
    // Poll the Gate at most every 30 s (2x the 30 s heartbeat TTL); a revoked
    // device, closed Gate or removed/expired ACL stops the tunnel on the next
    // verify. This mirrors A-line's 1 s agent polling upper bound, scaled to
    // mobile without a persistent socket.
    timer.schedule(deadline: .now() + .seconds(30), repeating: .seconds(30))
    timer.setEventHandler { [weak self] in
      self?.verifyAuthorizationWithGate()
    }
    timer.resume()
    verifyTimer = timer
  }

  private func expireTunnel(reason: String) {
    guard started else { return }
    os_log("authorization expired at %{public}lld; stopping tunnel",
           log: OverlayTunnelProvider.log, type: .info, expiresAtMs)
    shutdownAndCancel(
      code: reason,
      message: "Gate route authorization expired",
      systemCode: 3
    )
  }

  private func verifyAuthorizationWithGate() {
    guard started, let profileId = lastAcceptedProfileId, let gateUrl = lastGateUrl else { return }
    guard let profileData = try? OverlayProfileStore.loadProfileData(profileId: profileId).get(),
      let profileObject = try? JSONSerialization.jsonObject(with: profileData, options: []) as? [String: Any]
    else {
      stopForRevocation(code: "profile_missing")
      return
    }
    let stripped = OverlayProvisioningSupport.stripPrivateKey(profileObject)
    OverlayGateClient.shared.verifyRouteAuthorization(gateUrl: gateUrl, profile: stripped) { [weak self] result in
      guard let self = self else { return }
      switch result {
      case .success:
        return
      case .failure(let error):
        if OverlayTunnelLifecycle.shouldStopAfterVerifyFailure(code: error.code) {
          self.stopForRevocation(code: error.code)
        }
      }
    }
  }

  private func stopForRevocation(code: String) {
    guard started else { return }
    os_log("Gate authorization no longer valid (%{public}@); stopping tunnel",
           log: OverlayTunnelProvider.log, type: .error, code)
    shutdownAndCancel(
      code: code,
      message: "Gate revoked or denied the overlay route",
      systemCode: 4
    )
  }

  /// Stops the WireGuard adapter on this provider and asks the system to tear
  /// the tunnel down with an error, so the app observes disconnected + the
  /// recorded reason rather than a silent drop.
  private func shutdownAndCancel(code: String, message: String, systemCode: Int) {
    guard started else { return }
    started = false
    expiryTimer?.cancel()
    expiryTimer = nil
    verifyTimer?.cancel()
    verifyTimer = nil
    OverlaySharedState.writeLastError(code: code, message: message, attemptId: nil)
    let failure = NSError(
      domain: "com.soundtitle.soundtitle.overlay",
      code: systemCode,
      userInfo: [NSLocalizedDescriptionKey: "\(code): \(message)"]
    )
    #if canImport(WireGuardKit)
    adapter.stop { _ in
      self.cancelTunnelWithError(failure)
    }
    #else
    cancelTunnelWithError(failure)
    #endif
  }

  private func failStart(
    code: String,
    message: String,
    attemptId: String?,
    completionHandler: @escaping (Error?) -> Void
  ) {
    os_log("startTunnel failed: %{public}@ — %{public}@", log: OverlayTunnelProvider.log, type: .error, code, message)
    OverlaySharedState.writeLastError(code: code, message: message, attemptId: attemptId)
    completionHandler(
      NSError(
        domain: "com.soundtitle.soundtitle.overlay",
        code: 2,
        userInfo: [NSLocalizedDescriptionKey: "\(code): \(message)"]
      ))
  }

  #if canImport(WireGuardKit)
  private static func code(for error: WireGuardAdapterError) -> String {
    switch error {
    case .cannotLocateTunnelFileDescriptor:
      return "tunnel_file_descriptor_unavailable"
    case .invalidState:
      return "adapter_invalid_state"
    case .dnsResolution:
      return "endpoint_dns_resolution_failed"
    case .setNetworkSettings:
      return "tunnel_network_settings_failed"
    case .startWireGuardBackend(let code):
      return "wireguard_backend_failed_\(code)"
    }
  }

  private static func message(for error: WireGuardAdapterError) -> String {
    switch error {
    case .cannotLocateTunnelFileDescriptor:
      return "could not locate tunnel file descriptor"
    case .invalidState:
      return "WireGuard adapter was in an invalid state"
    case .dnsResolution(let dnsErrors):
      return "endpoint DNS resolution failed: \(dnsErrors.map { $0.address }.joined(separator: ", "))"
    case .setNetworkSettings(let underlying):
      return "setting tunnel network settings failed: \(underlying.localizedDescription)"
    case .startWireGuardBackend(let code):
      return "starting WireGuard backend failed with code \(code)"
    }
  }
  #endif
}
