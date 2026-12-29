import Foundation

/// Error returned by the native Gate client. `code` mirrors A-line's
/// `NetworkReason` snake_case values when the Gate answered, or a local
/// transport code when it did not.
struct OverlayGateError: Error, Equatable {
  let code: String
  let message: String
}

/// Native client for the A-line Gate control plane:
/// `POST <gateUrl>/v1/call` with `{"op":"gate_network","args":{"request":{...}}}`.
/// Only public keys, device ids, session credentials and the signed profile are
/// exchanged. WireGuard and Ed25519 private keys never enter this client.
final class OverlayGateClient {
  static let shared = OverlayGateClient()

  private static let maxResponseBytes = 1024 * 1024
  private let session: URLSession

  init(session: URLSession = .shared) {
    self.session = session
  }

  /// Only HTTP(S) URLs with an explicit host are accepted. Plain `http` is
  /// allowed for loopback/test Gate endpoints; production Gate URLs should be
  /// HTTPS. Cleartext HTTP to non-loopback hosts is additionally subject to
  /// iOS App Transport Security (Info.plist), which is left at the secure
  /// default (no NSAllowsArbitraryLoads).
  static func isValidGateUrl(_ text: String) -> Bool {
    guard text.count <= 512, !text.contains(where: { $0.isWhitespace }),
      let components = URLComponents(string: text),
      let scheme = components.scheme?.lowercased(),
      scheme == "http" || scheme == "https",
      let host = components.host, !host.isEmpty
    else {
      return false
    }
    if scheme == "http" {
      let lowered = host.lowercased()
      let isLoopback = lowered == "localhost" || lowered == "127.0.0.1" || lowered == "::1"
      // Local-network testing addresses (private RFC1918 or .local) are also
      // allowed for plain http; public hosts must use https.
      if !isLoopback && !isPrivateTestHost(lowered) {
        return false
      }
    }
    return true
  }

  private static func isPrivateTestHost(_ host: String) -> Bool {
    if host.hasSuffix(".local") { return true }
    guard let value = OverlayIPv4CIDR.parseIPv4(host) else { return false }
    let privateRanges = [
      OverlayIPv4CIDR(address: 0x0A00_0000, prefix: 8),  // 10.0.0.0/8
      OverlayIPv4CIDR(address: 0xAC10_0000, prefix: 12),  // 172.16.0.0/12
      OverlayIPv4CIDR(address: 0xC0A8_0000, prefix: 16),  // 192.168.0.0/16
    ]
    return privateRanges.contains { $0.contains(value) }
  }

  /// Parses the `{"op":"gate_network"}` envelope returned by the backend.
  static func parseEnvelope(_ data: Data, httpStatusCode: Int) -> Result<Any, OverlayGateError> {
    guard httpStatusCode == 200 else {
      return .failure(OverlayGateError(code: "gate_http_\(httpStatusCode)",
                                       message: "gate returned HTTP \(httpStatusCode)"))
    }
    guard let object = try? JSONSerialization.jsonObject(with: data, options: []) else {
      return .failure(OverlayGateError(code: "gate_invalid_response", message: "gate response is not JSON"))
    }
    guard let dict = object as? [String: Any], let ok = dict["ok"] as? Bool else {
      return .failure(OverlayGateError(code: "gate_invalid_response", message: "gate response has no ok field"))
    }
    if ok {
      return .success(dict["result"] ?? NSNull())
    }
    let reason = dict["reason"] as? String ?? "gate_rejected"
    let message = dict["message"] as? String ?? "gate rejected the request"
    return .failure(OverlayGateError(code: reason, message: message))
  }

  private func call(
    gateUrl: String,
    op: String,
    fields: [String: Any],
    completion: @escaping (Result<Any, OverlayGateError>) -> Void
  ) {
    guard Self.isValidGateUrl(gateUrl), let base = URL(string: gateUrl) else {
      completion(.failure(OverlayGateError(code: "gate_url_invalid", message: "gateUrl is not http(s)")))
      return
    }
    guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
      completion(.failure(OverlayGateError(code: "gate_url_invalid", message: "gateUrl could not be parsed")))
      return
    }
    let trimmedPath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    components.path = (trimmedPath.isEmpty ? "" : "/" + trimmedPath) + "/v1/call"
    guard let url = components.url else {
      completion(.failure(OverlayGateError(code: "gate_url_invalid", message: "gate call URL is invalid")))
      return
    }
    var request = fields
    request["protocol"] = OverlayConstants.gateProtocol
    request["op"] = op
    let body: [String: Any] = ["op": "gate_network", "args": ["request": request]]
    guard let bodyData = try? JSONSerialization.data(withJSONObject: body, options: []) else {
      completion(.failure(OverlayGateError(code: "gate_request_invalid", message: "request could not be serialized")))
      return
    }
    var urlRequest = URLRequest(url: url)
    urlRequest.httpMethod = "POST"
    urlRequest.httpBody = bodyData
    urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
    urlRequest.timeoutInterval = 15
    urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
    session.dataTask(with: urlRequest) { data, response, error in
      if let error = error {
        completion(.failure(OverlayGateError(code: "gate_unreachable", message: error.localizedDescription)))
        return
      }
      guard let http = response as? HTTPURLResponse else {
        completion(.failure(OverlayGateError(code: "gate_invalid_response", message: "no HTTP response")))
        return
      }
      let payload = data ?? Data()
      guard payload.count <= Self.maxResponseBytes else {
        completion(.failure(OverlayGateError(code: "gate_response_too_large", message: "gate response exceeded limit")))
        return
      }
      completion(Self.parseEnvelope(payload, httpStatusCode: http.statusCode))
    }.resume()
  }

  func registerDevice(
    gateUrl: String,
    enrollmentToken: String,
    publicKeyB64: String,
    wireguardPublicKeyB64: String,
    displayName: String,
    kind: String,
    completion: @escaping (Result<[String: Any], OverlayGateError>) -> Void
  ) {
    call(
      gateUrl: gateUrl,
      op: "register_device",
      fields: [
        "enrollment_token": enrollmentToken,
        "public_key_b64": publicKeyB64,
        "wireguard_public_key": wireguardPublicKeyB64,
        "display_name": displayName,
        "kind": kind,
      ]
    ) { result in
      completion(result.flatMap { Self.asDictionary($0, code: "gate_invalid_response") })
    }
  }

  func beginAuth(
    gateUrl: String,
    deviceId: String,
    completion: @escaping (Result<String, OverlayGateError>) -> Void
  ) {
    call(gateUrl: gateUrl, op: "begin_auth", fields: ["device_id": deviceId]) { result in
      switch result.flatMap({ Self.asDictionary($0, code: "gate_invalid_response") }) {
      case .success(let dict):
        guard let nonce = dict["nonce"] as? String, !nonce.isEmpty else {
          completion(.failure(OverlayGateError(code: "gate_invalid_response", message: "begin_auth returned no nonce")))
          return
        }
        completion(.success(nonce))
      case .failure(let error):
        completion(.failure(error))
      }
    }
  }

  func finishAuth(
    gateUrl: String,
    deviceId: String,
    signatureB64: String,
    completion: @escaping (Result<OverlayDeviceSession, OverlayGateError>) -> Void
  ) {
    call(
      gateUrl: gateUrl,
      op: "finish_auth",
      fields: ["device_id": deviceId, "signature_b64": signatureB64]
    ) { result in
      switch result.flatMap({ Self.asDictionary($0, code: "gate_invalid_response") }) {
      case .success(let dict):
        guard let credential = dict["session_credential"] as? String, !credential.isEmpty,
          let expiresAtMs = (dict["expires_at_ms"] as? NSNumber)?.int64Value
        else {
          completion(.failure(OverlayGateError(code: "gate_invalid_response", message: "finish_auth returned no session")))
          return
        }
        completion(
          .success(
            OverlayDeviceSession(
              deviceId: deviceId,
              sessionCredential: credential,
              expiresAtMs: expiresAtMs
            )))
      case .failure(let error):
        completion(.failure(error))
      }
    }
  }

  func heartbeat(
    gateUrl: String,
    deviceId: String,
    sessionCredential: String,
    completion: @escaping (Result<Void, OverlayGateError>) -> Void
  ) {
    call(
      gateUrl: gateUrl,
      op: "heartbeat",
      fields: ["device_id": deviceId, "session_credential": sessionCredential]
    ) { result in
      switch result {
      case .success:
        completion(.success(()))
      case .failure(let error):
        completion(.failure(error))
      }
    }
  }

  func issueRouteAuthorization(
    gateUrl: String,
    deviceId: String,
    sessionCredential: String,
    profileId: String,
    ttlMs: Int?,
    completion: @escaping (Result<[String: Any], OverlayGateError>) -> Void
  ) {
    var fields: [String: Any] = [
      "device_id": deviceId,
      "session_credential": sessionCredential,
      "profile_id": profileId,
    ]
    if let ttlMs = ttlMs {
      fields["ttl_ms"] = ttlMs
    }
    call(gateUrl: gateUrl, op: "issue_route_authorization", fields: fields) { result in
      completion(result.flatMap { Self.asDictionary($0, code: "gate_invalid_response") })
    }
  }

  func verifyRouteAuthorization(
    gateUrl: String,
    profile: [String: Any],
    completion: @escaping (Result<Void, OverlayGateError>) -> Void
  ) {
    call(gateUrl: gateUrl, op: "verify_route_authorization", fields: ["profile": profile]) { result in
      switch result {
      case .success:
        completion(.success(()))
      case .failure(let error):
        completion(.failure(error))
      }
    }
  }

  func networkStatus(
    gateUrl: String,
    completion: @escaping (Result<[String: Any], OverlayGateError>) -> Void
  ) {
    call(gateUrl: gateUrl, op: "network_status", fields: [:]) { result in
      completion(result.flatMap { Self.asDictionary($0, code: "gate_invalid_response") })
    }
  }

  /// `heartbeat` returning the DevicePresence object (virtual_ip, online,
  /// revoked, ...) so the app can report its own presence without secrets.
  func heartbeatPresence(
    gateUrl: String,
    deviceId: String,
    sessionCredential: String,
    completion: @escaping (Result<[String: Any], OverlayGateError>) -> Void
  ) {
    call(
      gateUrl: gateUrl,
      op: "heartbeat",
      fields: ["device_id": deviceId, "session_credential": sessionCredential]
    ) { result in
      completion(result.flatMap { Self.asDictionary($0, code: "gate_invalid_response") })
    }
  }

  /// Read-only `discover` with the device session. Returns the raw array.
  func discover(
    gateUrl: String,
    deviceId: String,
    sessionCredential: String,
    completion: @escaping (Result<[[String: Any]], OverlayGateError>) -> Void
  ) {
    call(
      gateUrl: gateUrl,
      op: "discover",
      fields: ["device_id": deviceId, "session_credential": sessionCredential]
    ) { result in
      switch result {
      case .success(let value):
        guard let array = value as? [[String: Any]] else {
          completion(.failure(OverlayGateError(code: "gate_invalid_response", message: "discover result is not an array")))
          return
        }
        completion(.success(array))
      case .failure(let error):
        completion(.failure(error))
      }
    }
  }

  /// `list_acls` (no session required on A line). Returns the raw ACL array.
  func listAcls(
    gateUrl: String,
    completion: @escaping (Result<[[String: Any]], OverlayGateError>) -> Void
  ) {
    call(gateUrl: gateUrl, op: "list_acls", fields: [:]) { result in
      switch result {
      case .success(let value):
        guard let array = value as? [[String: Any]] else {
          completion(.failure(OverlayGateError(code: "gate_invalid_response", message: "list_acls result is not an array")))
          return
        }
        completion(.success(array))
      case .failure(let error):
        completion(.failure(error))
      }
    }
  }

  /// `revoke_device`: authenticated revocation of `targetDeviceId` by `deviceId`.
  func revokeDevice(
    gateUrl: String,
    deviceId: String,
    sessionCredential: String,
    targetDeviceId: String,
    completion: @escaping (Result<Void, OverlayGateError>) -> Void
  ) {
    call(
      gateUrl: gateUrl,
      op: "revoke_device",
      fields: [
        "device_id": deviceId,
        "session_credential": sessionCredential,
        "target_device_id": targetDeviceId,
      ]
    ) { result in
      switch result {
      case .success:
        completion(.success(()))
      case .failure(let error):
        completion(.failure(error))
      }
    }
  }

  private static func asDictionary(_ value: Any, code: String) -> Result<[String: Any], OverlayGateError> {
    guard let dict = value as? [String: Any] else {
      return .failure(OverlayGateError(code: code, message: "gate result is not an object"))
    }
    return .success(dict)
  }
}
