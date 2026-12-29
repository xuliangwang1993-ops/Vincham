import Foundation

/// Pre-provisioned native bootstrap for one overlay profile. It carries the
/// Gate address and the pinned route-authorization trust anchor; the signed
/// route profile fetched later can never supply its own authority key.
struct OverlayBootstrap: Equatable {
  let profileId: String
  let gateUrl: String
  let authorityPublicKey: Data
  let enrollmentToken: String?
  let displayName: String
  let kind: String

  static let allowedKinds: Set<String> = ["phone", "server", "desktop", "tablet", "gateway"]
}

enum OverlayBootstrapParser {
  /// Parses either a single bootstrap object or a `{"profiles": {id: {...}}}`
  /// document. The object's `profileId` must equal the requested profileId.
  static func parse(_ data: Data, expectedProfileId: String) -> Result<OverlayBootstrapRequest, OverlayProfileError> {
    guard OverlayProfileValidator.isValidProfileId(expectedProfileId) else {
      return .failure(OverlayProfileError(code: "invalid_profile_id", message: "profileId has invalid characters"))
    }
    guard data.count > 0, data.count <= 64 * 1024 else {
      return .failure(OverlayProfileError(code: "bootstrap_invalid", message: "bootstrap is empty or too large"))
    }
    guard let root = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
      return .failure(OverlayProfileError(code: "bootstrap_invalid", message: "bootstrap is not a JSON object"))
    }
    let object: [String: Any]
    if let profiles = root["profiles"] {
      guard let map = profiles as? [String: Any], let entry = map[expectedProfileId] as? [String: Any] else {
        return .failure(
          OverlayProfileError(
            code: "bootstrap_missing", message: "no bootstrap entry for this profileId"))
      }
      object = entry
    } else {
      object = root
    }
    guard let profileId = object["profileId"] as? String, profileId == expectedProfileId else {
      return .failure(
        OverlayProfileError(code: "bootstrap_mismatch", message: "bootstrap profileId does not match requested profileId"))
    }
    guard let gateUrl = object["gateUrl"] as? String, !gateUrl.isEmpty, gateUrl.count <= 512,
      OverlayGateClient.isValidGateUrl(gateUrl)
    else {
      return .failure(
        OverlayProfileError(code: "gate_url_invalid", message: "bootstrap gateUrl must be an http(s) URL"))
    }
    guard let authorityText = object["authorityPublicKey"] as? String,
      let authority = Data(base64Encoded: authorityText), authority.count == 32
    else {
      return .failure(
        OverlayProfileError(
          code: "authorization_key_missing",
          message: "bootstrap authorityPublicKey must be a base64 32-byte Ed25519 public key"
        ))
    }
    var enrollmentToken: String?
    if let raw = object["enrollmentToken"], !(raw is NSNull) {
      guard let token = raw as? String, !token.isEmpty, token.count <= 512,
        !token.contains(where: { $0.isWhitespace })
      else {
        return .failure(
          OverlayProfileError(code: "bootstrap_invalid", message: "enrollmentToken must be a non-empty token"))
      }
      enrollmentToken = token
    }
    let displayName = (object["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !displayName.isEmpty, displayName.count <= 64 else {
      return .failure(OverlayProfileError(code: "bootstrap_invalid", message: "displayName is missing or too long"))
    }
    let kind = (object["kind"] as? String) ?? "phone"
    guard OverlayBootstrap.allowedKinds.contains(kind) else {
      return .failure(OverlayProfileError(code: "bootstrap_invalid", message: "kind is not a supported device kind"))
    }
    return .success(
      OverlayBootstrapRequest(
        bootstrap: OverlayBootstrap(
          profileId: profileId,
          gateUrl: gateUrl,
          authorityPublicKey: authority,
          enrollmentToken: enrollmentToken,
          displayName: displayName,
          kind: kind
        )))
  }
}

/// Parser output wrapper: keeps the raw field names close to their use site.
struct OverlayBootstrapRequest: Equatable {
  let bootstrap: OverlayBootstrap
}

/// Reads the pre-provisioned bootstrap from the App Group container
/// (`vincham-overlay-bootstrap.json`) or the App Group defaults key
/// `vincham.overlay.bootstrap.v1`. Missing file/key fails closed.
enum OverlayBootstrapStore {
  private static let defaultsKey = "vincham.overlay.bootstrap.v1"
  private static let fileName = "vincham-overlay-bootstrap.json"

  static func loadBootstrapData(profileId: String) -> Result<Data, OverlayProfileError> {
    guard OverlayProfileValidator.isValidProfileId(profileId) else {
      return .failure(OverlayProfileError(code: "invalid_profile_id", message: "profileId has invalid characters"))
    }
    if let fileData = readContainerFile() {
      return .success(fileData)
    }
    if let defaults = UserDefaults(suiteName: OverlayConstants.appGroupSuite),
      let text = defaults.string(forKey: defaultsKey),
      let data = text.data(using: .utf8)
    {
      return .success(data)
    }
    return .failure(
      OverlayProfileError(
        code: "bootstrap_missing",
        message: "no pre-provisioned overlay bootstrap (gateUrl and authorityPublicKey) for this profile"
      ))
  }

  static func loadBootstrap(profileId: String) -> Result<OverlayBootstrap, OverlayProfileError> {
    switch loadBootstrapData(profileId: profileId) {
    case .failure(let error):
      return .failure(error)
    case .success(let data):
      switch OverlayBootstrapParser.parse(data, expectedProfileId: profileId) {
      case .success(let request):
        return .success(request.bootstrap)
      case .failure(let error):
        return .failure(error)
      }
    }
  }

  private static func readContainerFile() -> Data? {
    guard let container = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: OverlayConstants.appGroupSuite)
    else {
      return nil
    }
    let url = container.appendingPathComponent(fileName)
    return try? Data(contentsOf: url)
  }
}
