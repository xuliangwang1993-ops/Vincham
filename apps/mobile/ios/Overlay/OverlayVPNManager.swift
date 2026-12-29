import Foundation
import NetworkExtension

/// Owns the NETunnelProviderManager lifecycle for the Vincham Overlay.
/// State is always derived from the system's NEVPNConnection.status plus the
/// provider's recorded failure; nothing is reported as connected unless the
/// system reports .connected.
final class OverlayVPNManager {
  static let shared = OverlayVPNManager()

  private let workQueue = DispatchQueue(label: "com.soundtitle.overlay.vpn-manager")
  private var manager: NETunnelProviderManager?
  private var statusObserver: NSObjectProtocol?
  private var expiryTimer: DispatchSourceTimer?

  private init() {}

  // MARK: - Public operations (always called with a FlutterResult on main)

  func connect(profileId: String, result: @escaping ([String: Any]) -> Void) {
    guard OverlayProfileValidator.isValidProfileId(profileId) else {
      deliver(result, OverlayPayload.state(
        OverlayConstants.stateError, ok: false,
        code: "invalid_profile_id", message: "profileId has invalid characters", profileId: profileId))
      return
    }
    // Validate the local protected profile before touching any VPN preference.
    let profilDataResult = OverlayProfileStore.loadProfileData(profileId: profileId)
    let data: Data
    switch profilDataResult {
    case .success(let value):
      data = value
    case .failure(let error):
      deliver(result, OverlayPayload.state(
        OverlayConstants.stateError, ok: false,
        code: error.code, message: error.message, profileId: profileId))
      return
    }
    let authorityKey: Data
    switch OverlayProfileStore.loadAuthorityPublicKey(profileId: profileId) {
    case .success(let value):
      authorityKey = value
    case .failure(let error):
      deliver(result, OverlayPayload.state(
        OverlayConstants.stateError, ok: false,
        code: error.code, message: error.message, profileId: profileId))
      return
    }
    switch OverlayProfileValidator.validate(
      data,
      expectedProfileId: profileId,
      authorityPublicKey: authorityKey,
      nowMs: Int64(Date().timeIntervalSince1970 * 1000),
      localAddresses: OverlayLocalNetworkScanner.localIPv4Addresses()
    ) {
    case .success:
      break
    case .failure(let error):
      deliver(result, OverlayPayload.state(
        OverlayConstants.stateError, ok: false,
        code: error.code, message: error.message, profileId: profileId))
      return
    }
    workQueue.async { [weak self] in
      guard let self = self else { return }
      self.loadManagers { loadError in
        if let loadError = loadError {
          let nsError = loadError as NSError
          let message = "\(loadError.localizedDescription) (\(nsError.domain) \(nsError.code))"
          self.deliver(result, OverlayPayload.state(
            OverlayConstants.stateError, ok: false,
            code: "vpn_manager_unavailable", message: message, profileId: profileId))
          return
        }
        guard let current = self.manager else {
          self.createManagerAndConnect(profileId: profileId, result: result)
          return
        }
        let status = current.connection.status
        switch status {
        case .connected, .connecting, .reasserting:
          let activeProfile = (current.protocolConfiguration as? NETunnelProviderProtocol)?
            .providerConfiguration?["profileId"] as? String
          if activeProfile == profileId {
            // Same profile already active or starting: report truthfully without
            // issuing a second startVPNTunnel request.
            self.deliver(result, OverlayPayload.state(
              self.mapStatus(status, hasError: false), ok: true,
              code: status == .connected ? nil : "already_connecting",
              message: status == .connected ? nil : "a tunnel transition is already in progress",
              profileId: profileId))
          } else {
            // A different profile is active. Never silently switch; report the
            // real state and require an explicit disconnect first.
            self.deliver(result, OverlayPayload.state(
              OverlayConstants.stateConnected, ok: false,
              code: "profile_conflict",
              message: "another overlay profile is active; disconnect it first",
              profileId: activeProfile ?? profileId))
          }
          return
        case .disconnecting:
          self.deliver(result, OverlayPayload.state(
            OverlayConstants.stateDisconnecting, ok: false,
            code: "busy_disconnecting", message: "tunnel is still disconnecting", profileId: profileId))
          return
        case .disconnected, .invalid:
          self.configureAndStart(current, profileId: profileId, result: result)
        @unknown default:
          self.deliver(result, OverlayPayload.state(
            OverlayConstants.stateError, ok: false,
            code: "unknown_vpn_status", message: "unrecognized VPN status \(status.rawValue)",
            profileId: profileId))
        }
      }
    }
  }

  func disconnect(result: @escaping ([String: Any]) -> Void) {
    workQueue.async { [weak self] in
      guard let self = self else { return }
      self.loadManagers { loadError in
        if let loadError = loadError {
          let nsError = loadError as NSError
          let message = "\(loadError.localizedDescription) (\(nsError.domain) \(nsError.code))"
          self.deliver(result, OverlayPayload.state(
            OverlayConstants.stateError, ok: false,
            code: "vpn_manager_unavailable", message: message))
          return
        }
        guard let current = self.manager else {
          OverlaySharedState.clearLastError()
          self.deliver(result, OverlayPayload.state(
            OverlayConstants.stateDisconnected, ok: true, message: "no tunnel configuration exists"))
          return
        }
        switch current.connection.status {
        case .connected, .connecting, .reasserting:
          OverlaySharedState.clearLastError()
          current.connection.stopVPNTunnel()
          self.deliver(result, OverlayPayload.state(
            OverlayConstants.stateDisconnecting, ok: true, message: "disconnect requested"))
        case .disconnecting:
          self.deliver(result, OverlayPayload.state(
            OverlayConstants.stateDisconnecting, ok: true, message: "already disconnecting"))
        case .disconnected, .invalid:
          OverlaySharedState.clearLastError()
          self.deliver(result, OverlayPayload.state(
            OverlayConstants.stateDisconnected, ok: true, message: "tunnel is already disconnected"))
        @unknown default:
          self.deliver(result, OverlayPayload.state(
            OverlayConstants.stateError, ok: false,
            code: "unknown_vpn_status", message: "unrecognized VPN status \(current.connection.status.rawValue)"))
        }
      }
    }
  }

  func status(result: @escaping ([String: Any]) -> Void) {
    workQueue.async { [weak self] in
      guard let self = self else { return }
      self.loadManagers { loadError in
        if let loadError = loadError {
          let nsError = loadError as NSError
          let message = "\(loadError.localizedDescription) (\(nsError.domain) \(nsError.code))"
          self.deliver(result, OverlayPayload.state(
            OverlayConstants.stateError, ok: false,
            code: "vpn_manager_unavailable", message: message))
          return
        }
        let payload = self.currentStatusPayload()
        if let active = payload["profileId"] as? String {
          self.scheduleExpiryFromStoredProfile(profileId: active)
        }
        self.deliver(result, payload)
      }
    }
  }

  func status(profileId: String, result: @escaping ([String: Any]) -> Void) {
    workQueue.async { [weak self] in
      guard let self = self else { return }
      self.loadManagers { loadError in
        if let loadError = loadError {
          let nsError = loadError as NSError
          let message = "\(loadError.localizedDescription) (\(nsError.domain) \(nsError.code))"
          self.deliver(result, OverlayPayload.state(
            OverlayConstants.stateError, ok: false,
            code: "vpn_manager_unavailable", message: message, profileId: profileId))
          return
        }
        let payload = self.currentStatusPayload()
        let activeProfile = payload["profileId"] as? String
        if activeProfile == nil || activeProfile == profileId {
          if activeProfile == profileId {
            self.scheduleExpiryFromStoredProfile(profileId: profileId)
          }
          self.deliver(result, payload)
        } else {
          self.deliver(result, OverlayPayload.state(
            OverlayConstants.stateDisconnected, ok: true,
            message: "active VPN profile is a different overlay profile",
            profileId: profileId))
        }
      }
    }
  }

  // MARK: - Internal

  private func currentStatusPayload() -> [String: Any] {
    guard let current = self.manager else {
      return OverlayPayload.state(OverlayConstants.stateDisconnected, ok: true)
    }
    let status = current.connection.status
    let profileId = (current.protocolConfiguration as? NETunnelProviderProtocol)?
      .providerConfiguration?["profileId"] as? String
    let lastError = OverlaySharedState.readLastError()
    switch status {
    case .connected:
      return OverlayPayload.state(OverlayConstants.stateConnected, ok: true, profileId: profileId)
    case .connecting, .reasserting:
      return OverlayPayload.state(OverlayConstants.stateConnecting, ok: true, profileId: profileId)
    case .disconnecting:
      return OverlayPayload.state(OverlayConstants.stateDisconnecting, ok: true, profileId: profileId)
    case .disconnected, .invalid:
      if let lastError = lastError {
        return OverlayPayload.state(
          OverlayConstants.stateError, ok: false,
          code: lastError.code, message: lastError.message, profileId: profileId)
      }
      return OverlayPayload.state(OverlayConstants.stateDisconnected, ok: true, profileId: profileId)
    @unknown default:
      return OverlayPayload.state(
        OverlayConstants.stateError, ok: false,
        code: "unknown_vpn_status", message: "unrecognized VPN status \(status.rawValue)",
        profileId: profileId)
    }
  }

  private func mapStatus(_ status: NEVPNStatus, hasError: Bool) -> String {
    switch status {
    case .connected:
      return OverlayConstants.stateConnected
    case .connecting, .reasserting:
      return OverlayConstants.stateConnecting
    case .disconnecting:
      return OverlayConstants.stateDisconnecting
    case .disconnected, .invalid:
      return hasError ? OverlayConstants.stateError : OverlayConstants.stateDisconnected
    @unknown default:
      return OverlayConstants.stateError
    }
  }

  private func loadManagers(completion: @escaping (Error?) -> Void) {
    NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, error in
      guard let self = self else { return }
      let matching = (managers ?? []).first { manager in
        (manager.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
          == OverlayConstants.extensionBundleIdentifier
      }
      self.manager = matching
      if let matching = matching {
        self.installStatusObserverIfNeeded(for: matching)
      }
      self.workQueue.async {
        completion(error)
      }
    }
  }

  private func installStatusObserverIfNeeded(for manager: NETunnelProviderManager) {
    if statusObserver != nil { return }
    statusObserver = NotificationCenter.default.addObserver(
      forName: .NEVPNStatusDidChange,
      object: manager.connection,
      queue: nil
    ) { [weak self] notification in
      guard let self = self,
        let connection = notification.object as? NEVPNConnection
      else { return }
      let status = connection.status
      if status == .connected {
        OverlaySharedState.clearLastError()
      }
    }
  }

  private func createManagerAndConnect(profileId: String, result: @escaping ([String: Any]) -> Void) {
    // First connect has no manager yet: saveToPreferences triggers the system
    // "Add VPN Configurations" consent prompt on device.
    let newManager = NETunnelProviderManager()
    newManager.localizedDescription = "Vincham Overlay"
    newManager.isEnabled = true
    newManager.isOnDemandEnabled = false
    let proto = NETunnelProviderProtocol()
    proto.providerBundleIdentifier = OverlayConstants.extensionBundleIdentifier
    proto.serverAddress = "overlay.vincham.local"
    proto.providerConfiguration = ["profileId": profileId]
    newManager.protocolConfiguration = proto
    manager = newManager
    configureAndStart(newManager, profileId: profileId, result: result)
  }

  private func configureAndStart(
    _ target: NETunnelProviderManager,
    profileId: String,
    result: @escaping ([String: Any]) -> Void
  ) {
    OverlaySharedState.clearLastError()
    let existingProfile = (target.protocolConfiguration as? NETunnelProviderProtocol)?
      .providerConfiguration?["profileId"] as? String
    if existingProfile != profileId || target.protocolConfiguration == nil {
      let proto = NETunnelProviderProtocol()
      proto.providerBundleIdentifier = OverlayConstants.extensionBundleIdentifier
      proto.serverAddress = "overlay.vincham.local"
      proto.providerConfiguration = ["profileId": profileId]
      target.protocolConfiguration = proto
    }
    target.isEnabled = true
    target.isOnDemandEnabled = false
    target.localizedDescription = "Vincham Overlay"

    // saveToPreferences is what triggers the system "Allow VPN configuration?"
    // consent prompt the first time. If the user denies it, this throws.
    target.saveToPreferences { [weak self] saveError in
      guard let self = self else { return }
      if let saveError = saveError {
        let nsError = saveError as NSError
        let code: String
        if nsError.domain == "NEVPNErrorDomain" && nsError.code == 5 {
          code = "vpn_consent_denied_or_save_failed"
        } else if nsError.domain == "NEVPNErrorDomain" && nsError.code == 1 {
          code = "vpn_configuration_invalid"
        } else {
          code = "vpn_configuration_save_failed"
        }
        self.deliver(result, OverlayPayload.state(
          OverlayConstants.stateError, ok: false,
          code: code,
          message: "saving VPN configuration failed (\(nsError.domain) \(nsError.code)): \(saveError.localizedDescription)",
          profileId: profileId))
        return
      }
      // Apple requires a reload after saving before the connection is valid.
      target.loadFromPreferences { [weak self] reloadError in
        guard let self = self else { return }
        if let reloadError = reloadError {
          self.deliver(result, OverlayPayload.state(
            OverlayConstants.stateError, ok: false,
            code: "vpn_configuration_reload_failed", message: reloadError.localizedDescription,
            profileId: profileId))
          return
        }
        guard (target.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
          == OverlayConstants.extensionBundleIdentifier,
          (target.protocolConfiguration as? NETunnelProviderProtocol)?
            .providerConfiguration?["profileId"] as? String == profileId
        else {
          self.deliver(result, OverlayPayload.state(
            OverlayConstants.stateError, ok: false,
            code: "vpn_configuration_mismatch",
            message: "saved VPN configuration does not match the requested overlay profile",
            profileId: profileId))
          return
        }
        self.installStatusObserverIfNeeded(for: target)
        let attemptId = UUID().uuidString
        do {
          try target.connection.startVPNTunnel(options: ["attemptId": attemptId as NSObject])
        } catch {
          let nsError = error as NSError
          self.deliver(result, OverlayPayload.state(
            OverlayConstants.stateError, ok: false,
            code: "vpn_start_failed",
            message: "startVPNTunnel failed (\(nsError.domain) \(nsError.code)): \(error.localizedDescription)",
            profileId: profileId))
          return
        }
        // Report the system's actual status right after the request, which is
        // normally .connecting. Do not claim connected here.
        let observed = target.connection.status
        if observed == .connected {
          self.deliver(result, OverlayPayload.state(
            OverlayConstants.stateConnected, ok: true, profileId: profileId))
        } else if observed == .connecting || observed == .reasserting {
          self.deliver(result, OverlayPayload.state(
            OverlayConstants.stateConnecting, ok: true,
            code: "connection_pending",
            message: "system VPN connection requested; waiting for connected status",
            profileId: profileId))
        } else if let lastError = OverlaySharedState.readLastError() {
          self.deliver(result, OverlayPayload.state(
            OverlayConstants.stateError, ok: false,
            code: lastError.code, message: lastError.message, profileId: profileId))
        } else {
          self.deliver(result, OverlayPayload.state(
            OverlayConstants.stateDisconnected, ok: false,
            code: "vpn_start_not_observed",
            message: "startVPNTunnel returned but the system status is \(observed.rawValue)",
            profileId: profileId))
        }
      }
    }
  }

  /// While this app is alive, schedule a local disconnect at the signed
  /// profile's expiresAtMs so an expired authorization does not keep a tunnel
  /// alive even when the extension's own timer is not running. Fail-closed:
  /// an expired profile triggers disconnect immediately; an unreadable profile
  /// cancels any pending timer.
  private func scheduleExpiryFromStoredProfile(profileId: String) {
    guard manager?.connection.status == .connected || manager?.connection.status == .connecting
    else { return }
    guard let data = try? OverlayProfileStore.loadProfileData(profileId: profileId).get() else {
      expiryTimer?.cancel()
      expiryTimer = nil
      return
    }
    guard let dict = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
      let expiresAtMs = (dict["expiresAtMs"] as? NSNumber)?.int64Value
    else { return }
    expiryTimer?.cancel()
    let now = OverlayProvisioningSupport.nowMs()
    if expiresAtMs <= now {
      OverlaySharedState.writeLastError(code: "authorization_expired",
                                        message: "Gate route authorization expired", attemptId: nil)
      manager?.connection.stopVPNTunnel()
      expiryTimer = nil
      return
    }
    let delayMs = Int(min(expiresAtMs - now, Int64(Int32.max)))
    let timer = DispatchSource.makeTimerSource(queue: workQueue)
    timer.schedule(deadline: .now() + .milliseconds(max(1, delayMs)))
    timer.setEventHandler { [weak self] in
      guard let self = self else { return }
      OverlaySharedState.writeLastError(code: "authorization_expired",
                                        message: "Gate route authorization expired", attemptId: nil)
      self.manager?.connection.stopVPNTunnel()
    }
    timer.resume()
    expiryTimer = timer
  }

  private func deliver(_ result: @escaping ([String: Any]) -> Void, _ payload: [String: Any]) {
    DispatchQueue.main.async {
      result(payload)
    }
  }
}
