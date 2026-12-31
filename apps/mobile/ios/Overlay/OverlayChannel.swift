import Flutter
import Foundation

/// Flutter method-channel bridge for `vincham/overlay`.
/// Methods: connect({profileId}), disconnect(), status(), provision({profileId}),
/// overlayProfiles({profileId}), revokeCurrentProfile({profileId, deviceId}).
/// Every method returns a map whose `state` field is one of
/// disconnected / connecting / connected / disconnecting / error.
/// `provision` additionally returns a boolean `configured` field and never
/// accepts key material from Dart.
final class OverlayChannel {
  static let shared = OverlayChannel()
  private var channel: FlutterMethodChannel?

  private init() {}

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: OverlayConstants.channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "connect":
      let args = call.arguments as? [String: Any] ?? [:]
      guard let profileId = args["profileId"] as? String, !profileId.isEmpty else {
        result(OverlayPayload.state(
          OverlayConstants.stateError, ok: false,
          code: "invalid_profile_id", message: "connect requires a non-empty string profileId"))
        return
      }
      OverlayVPNManager.shared.connect(profileId: profileId) { payload in
        result(payload)
      }
    case "disconnect":
      OverlayVPNManager.shared.disconnect { payload in
        result(payload)
      }
    case "status":
      OverlayVPNManager.shared.status { payload in
        result(payload)
      }
    case "overlayProfiles":
      let args = call.arguments as? [String: Any] ?? [:]
      guard let profileId = args["profileId"] as? String, !profileId.isEmpty else {
        var payload = OverlayPayload.state(
          OverlayConstants.stateError, ok: false,
          code: "invalid_profile_id", message: "overlayProfiles requires a non-empty string profileId")
        payload["configured"] = false
        payload["devices"] = [[String: Any]]()
        result(payload)
        return
      }
      OverlayProvisioner.shared.overlayProfiles(profileId: profileId) { payload in
        result(payload)
      }
    case "revokeCurrentProfile":
      let args = call.arguments as? [String: Any] ?? [:]
      guard let profileId = args["profileId"] as? String, !profileId.isEmpty,
        let deviceId = args["deviceId"] as? String, !deviceId.isEmpty
      else {
        var payload = OverlayPayload.state(
          OverlayConstants.stateError, ok: false,
          code: "invalid_request", message: "revokeCurrentProfile requires profileId and deviceId")
        payload["revoked"] = false
        result(payload)
        return
      }
      OverlayProvisioner.shared.revokeCurrentProfile(profileId: profileId, deviceId: deviceId) { payload in
        result(payload)
      }
    case "provision":
      let args = call.arguments as? [String: Any] ?? [:]
      guard let profileId = args["profileId"] as? String, !profileId.isEmpty else {
        var payload = OverlayPayload.state(
          OverlayConstants.stateError, ok: false,
          code: "invalid_profile_id", message: "provision requires a non-empty string profileId")
        payload["configured"] = false
        result(payload)
        return
      }
      OverlayProvisioner.shared.provision(profileId: profileId) { payload in
        result(payload)
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
