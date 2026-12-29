import Foundation

/// Native provisioning coordinator for one profileId:
/// 1. reads the pre-provisioned bootstrap (gateUrl + pinned Ed25519 authority
///    key + one-time enrollment token);
/// 2. pins the trust anchor in Keychain (never taken from a profile envelope);
/// 3. creates or loads the device-local Ed25519 + WireGuard key pair and
///    registers the device with the A-line Gate (`register_device`);
/// 4. obtains a device session with the A-line challenge/response
///    (`begin_auth` / `finish_auth`) and confirms presence (`heartbeat`);
/// 5. asks the Gate for a short-lived signed route authorization
///    (`issue_route_authorization`), merges the local-only WireGuard private
///    key, validates the complete profile locally and stores it in Keychain.
///
/// Every failure is explicit; no partial profile is imported and no key
/// material is ever returned to Dart.
final class OverlayProvisioner {
  static let shared = OverlayProvisioner()

  private let gate = OverlayGateClient.shared
  private let workQueue = DispatchQueue(label: "com.soundtitle.overlay.provisioner")
  private let sessionRenewMarginMs: Int64 = 30_000

  private init() {}

  func provision(profileId: String, completion: @escaping ([String: Any]) -> Void) {
    guard OverlayProfileValidator.isValidProfileId(profileId) else {
      deliver(completion, failurePayload(profileId: profileId, code: "invalid_profile_id",
                                         message: "profileId has invalid characters"))
      return
    }
    workQueue.async { [weak self] in
      guard let self = self else {
        let payload = OverlayPayload.state(
          OverlayConstants.stateError, ok: false, code: "provisioner_unavailable",
          message: "provisioner is unavailable", profileId: profileId)
        DispatchQueue.main.async { completion(payload) }
        return
      }
      self.runProvision(profileId: profileId, completion: completion)
    }
  }

  private func runProvision(profileId: String, completion: @escaping ([String: Any]) -> Void) {
    let bootstrap: OverlayBootstrap
    switch OverlayBootstrapStore.loadBootstrap(profileId: profileId) {
    case .success(let value):
      bootstrap = value
    case .failure(let error):
      finishFailure(profileId: profileId, error: error, completion: completion)
      return
    }

    // Trust anchor: pin the bootstrap key independently. If a different key
    // was pinned before, refuse rather than silently replacing it.
    switch pinAuthority(bootstrap: bootstrap) {
    case .failure(let error):
      finishFailure(profileId: profileId, error: error, completion: completion)
      return
    case .success:
      break
    }

    ensureDeviceRecord(profileId: profileId, bootstrap: bootstrap) { [weak self] recordResult in
      guard let self = self else { return }
      let record: OverlayDeviceRecord
      switch recordResult {
      case .success(let value):
        record = value
      case .failure(let error):
        self.finishFailure(profileId: profileId, error: error, completion: completion)
        return
      }
      self.continueAfterIdentity(
        profileId: profileId, record: record, bootstrap: bootstrap, completion: completion)
    }
  }

  private func continueAfterIdentity(
    profileId: String,
    record: OverlayDeviceRecord,
    bootstrap: OverlayBootstrap,
    completion: @escaping ([String: Any]) -> Void
  ) {
    ensureSession(profileId: profileId, record: record, bootstrap: bootstrap, allowRetry: true) { [weak self] sessionResult in
      guard let self = self else { return }
      let session: OverlayDeviceSession
      switch sessionResult {
      case .success(let value):
        session = value
      case .failure(let error):
        self.finishFailure(profileId: profileId, error: error, completion: completion)
        return
      }

      // Presence must be fresh before issue_route_authorization (authorize_online).
      self.gate.heartbeat(
        gateUrl: bootstrap.gateUrl, deviceId: record.deviceId, sessionCredential: session.sessionCredential
      ) { heartbeatResult in
        switch heartbeatResult {
        case .success:
          self.issueAndImport(profileId: profileId, record: record, session: session, bootstrap: bootstrap,
                              completion: completion)
        case .failure(let error):
          if error.code == "session_expired" || error.code == "permission_denied" {
            self.ensureSession(profileId: profileId, record: record, bootstrap: bootstrap, allowRetry: false) { renewed in
              switch renewed {
              case .success(let newSession):
                self.gate.heartbeat(
                  gateUrl: bootstrap.gateUrl, deviceId: record.deviceId,
                  sessionCredential: newSession.sessionCredential
                ) { retryHeartbeat in
                  switch retryHeartbeat {
                  case .success:
                    self.issueAndImport(profileId: profileId, record: record, session: newSession,
                                        bootstrap: bootstrap, completion: completion)
                  case .failure(let retryError):
                    self.finishFailure(profileId: profileId, error: retryError, completion: completion)
                  }
                }
              case .failure(let renewError):
                self.finishFailure(profileId: profileId, error: renewError, completion: completion)
              }
            }
          } else {
            self.finishFailure(profileId: profileId, error: error, completion: completion)
          }
        }
      }
    }
  }

  // MARK: - Trust anchor

  private func pinAuthority(bootstrap: OverlayBootstrap) -> Result<Void, OverlayProfileError> {
    switch OverlayProfileStore.loadAuthorityPublicKey(profileId: bootstrap.profileId) {
    case .success(let existing):
      if existing == bootstrap.authorityPublicKey {
        return .success(())
      }
      return .failure(
        OverlayProfileError(
          code: "authority_mismatch",
          message: "pinned Gate authority key differs from the bootstrap; refusing to replace the trust anchor"
        ))
    case .failure(let error):
      if error.code == "authorization_key_missing" {
        return OverlayProfileStore.savePinnedAuthorityKey(bootstrap.authorityPublicKey, profileId: bootstrap.profileId)
      }
      return .failure(error)
    }
  }

  // MARK: - Device identity / registration

  private func ensureDeviceRecord(
    profileId: String,
    bootstrap: OverlayBootstrap,
    completion: @escaping (Result<OverlayDeviceRecord, OverlayProfileError>) -> Void
  ) {
    switch OverlayProfileStore.loadDeviceRecord(profileId: profileId) {
    case .success(let record):
      guard OverlayIdentityCrypto.identityMatchesPublicKey(record.identity),
        OverlayIdentityCrypto.wireGuardKeyPairMatches(record.identity)
      else {
        completion(.failure(
          OverlayProfileError(code: "device_identity_invalid", message: "stored device identity key pair is inconsistent")))
        return
      }
      completion(.success(record))
      return
    case .failure(let error):
      guard error.code == "device_identity_missing" else {
        completion(.failure(error))
        return
      }
    }
    // First provision for this profile requires the Gate-issued one-time
    // enrollment token.
    guard let token = bootstrap.enrollmentToken else {
      completion(.failure(
        OverlayProfileError(
          code: "enrollment_token_missing",
          message: "no enrollmentToken in the pre-provisioned bootstrap; device cannot register"
        )))
      return
    }
    guard let identity = OverlayIdentityCrypto.generateIdentity() else {
      completion(.failure(
        OverlayProfileError(code: "device_identity_store_failed", message: "could not generate device identity keys")))
      return
    }
    gate.registerDevice(
      gateUrl: bootstrap.gateUrl,
      enrollmentToken: token,
      publicKeyB64: identity.identityPublicB64,
      wireguardPublicKeyB64: identity.wireguardPublicB64,
      displayName: bootstrap.displayName,
      kind: bootstrap.kind
    ) { result in
      switch result {
      case .success(let dict):
        guard let deviceId = dict["device_id"] as? String, !deviceId.isEmpty,
          OverlayProfileValidator.isValidToken(deviceId)
        else {
          completion(.failure(
            OverlayProfileError(code: "gate_invalid_response", message: "register_device returned no device_id")))
          return
        }
        let virtualIp = dict["virtual_ip"] as? String
        let record = OverlayDeviceRecord(
          identity: identity,
          deviceId: deviceId,
          virtualIp: virtualIp,
          registeredAtMs: OverlayProvisioningSupport.nowMs()
        )
        // Persist the locally generated key pair only after Gate registration
        // succeeded; it is stored only in this device's Keychain.
        switch OverlayProfileStore.saveDeviceRecord(record, profileId: profileId) {
        case .failure(let saveError):
          // The Gate already consumed the token; report the local storage
          // fault explicitly rather than pretending registration can retry.
          completion(.failure(saveError))
        case .success:
          completion(.success(record))
        }
      case .failure(let gateError):
        completion(.failure(OverlayProfileError(code: gateError.code, message: gateError.message)))
      }
    }
  }

  // MARK: - Session

  private func ensureSession(
    profileId: String,
    record: OverlayDeviceRecord,
    bootstrap: OverlayBootstrap,
    allowRetry: Bool,
    completion: @escaping (Result<OverlayDeviceSession, OverlayProfileError>) -> Void
  ) {
    _ = allowRetry
    switch OverlayProfileStore.loadSession(profileId: profileId) {
    case .success(let session):
      if session.deviceId == record.deviceId,
        OverlayProvisioningSupport.nowMs() + sessionRenewMarginMs < session.expiresAtMs
      {
        completion(.success(session))
        return
      }
    case .failure:
      break
    }
    authenticate(profileId: profileId, record: record, bootstrap: bootstrap, completion: completion)
  }

  private func authenticate(
    profileId: String,
    record: OverlayDeviceRecord,
    bootstrap: OverlayBootstrap,
    completion: @escaping (Result<OverlayDeviceSession, OverlayProfileError>) -> Void
  ) {
    gate.beginAuth(gateUrl: bootstrap.gateUrl, deviceId: record.deviceId) { [weak self] challengeResult in
      guard let self = self else { return }
      switch challengeResult {
      case .failure(let error):
        completion(.failure(OverlayProfileError(code: error.code, message: error.message)))
      case .success(let nonce):
        guard let signature = OverlayIdentityCrypto.signAuth(
          identity: record.identity, deviceId: record.deviceId, nonce: nonce)
        else {
          completion(.failure(OverlayProfileError(code: "device_identity_invalid", message: "could not sign auth challenge")))
          return
        }
        self.gate.finishAuth(
          gateUrl: bootstrap.gateUrl, deviceId: record.deviceId, signatureB64: signature
        ) { grantResult in
          switch grantResult {
          case .success(let session):
            if case .failure(let saveError) = OverlayProfileStore.saveSession(session, profileId: profileId) {
              completion(.failure(saveError))
              return
            }
            completion(.success(session))
          case .failure(let error):
            completion(.failure(OverlayProfileError(code: error.code, message: error.message)))
          }
        }
      }
    }
  }

  // MARK: - Authorization import

  private func issueAndImport(
    profileId: String,
    record: OverlayDeviceRecord,
    session: OverlayDeviceSession,
    bootstrap: OverlayBootstrap,
    completion: @escaping ([String: Any]) -> Void
  ) {
    gate.issueRouteAuthorization(
      gateUrl: bootstrap.gateUrl,
      deviceId: record.deviceId,
      sessionCredential: session.sessionCredential,
      profileId: profileId,
      ttlMs: nil
    ) { [weak self] issueResult in
      guard let self = self else { return }
      switch issueResult {
      case .failure(let error):
        self.finishFailure(profileId: profileId,
                           error: OverlayProfileError(code: error.code, message: error.message),
                           completion: completion)
      case .success(let issued):
        guard let signedProfile = issued["profile"] as? [String: Any] else {
          self.finishFailure(profileId: profileId,
                             error: OverlayProfileError(code: "gate_invalid_response",
                                                        message: "issue_route_authorization returned no profile"),
                             completion: completion)
          return
        }
        // The response's claimed authority key must not contradict the pinned
        // anchor. The pinned key below is what actually verifies the signature.
        let responseKey = issued["authority_public_key"] as? String
        guard OverlayProvisioningSupport.responseAuthorityMatches(
          responseKeyBase64: responseKey, pinnedKey: bootstrap.authorityPublicKey
        ) else {
          self.finishFailure(profileId: profileId,
                             error: OverlayProfileError(code: "authority_mismatch",
                                                        message: "Gate response authority key differs from the pinned anchor"),
                             completion: completion)
          return
        }
        // The Gate never supplies the device private key. Ignore anything that
        // arrived under that field and inject this device's local key.
        let merged = OverlayProvisioningSupport.mergeLocalPrivateKey(
          signedProfile: signedProfile, localPrivateKey: record.identity.wireguardPrivateB64)
        guard let profileData = try? JSONSerialization.data(withJSONObject: merged, options: []) else {
          self.finishFailure(profileId: profileId,
                             error: OverlayProfileError(code: "profile_invalid",
                                                        message: "signed profile could not be serialized"),
                             completion: completion)
          return
        }
        // Full local validation against the pinned trust anchor before import.
        switch OverlayProfileValidator.validate(
          profileData,
          expectedProfileId: profileId,
          authorityPublicKey: bootstrap.authorityPublicKey,
          nowMs: OverlayProvisioningSupport.nowMs(),
          localAddresses: OverlayLocalNetworkScanner.localIPv4Addresses()
        ) {
        case .failure(let error):
          self.finishFailure(profileId: profileId, error: error, completion: completion)
        case .success(let profile):
          guard self.profileMatchesLocalDevice(profile: profile, record: record) else {
            self.finishFailure(profileId: profileId,
                               error: OverlayProfileError(
                                 code: "device_identity_mismatch",
                                 message: "signed profile does not match this device identity or virtual address"),
                               completion: completion)
            return
          }
          switch OverlayProfileStore.saveProfileData(profileData, profileId: profileId) {
          case .failure(let error):
            self.finishFailure(profileId: profileId, error: error, completion: completion)
          case .success:
            // Read back and validate exactly what the extension will read.
            self.finishSuccess(profileId: profileId, profile: profile, completion: completion)
          }
        }
      }
    }
  }

  private func profileMatchesLocalDevice(profile: OverlayValidatedProfile, record: OverlayDeviceRecord) -> Bool {
    guard profile.deviceId == record.deviceId,
      profile.privateKey == record.identity.wireguardPrivateB64
    else {
      return false
    }
    if let virtualIp = record.virtualIp {
      guard profile.interfaceAddress == "\(virtualIp)/32" else { return false }
    }
    return true
  }

  // MARK: - Completion payloads

  // MARK: - Read-only profile/device status and self revocation

  /// `overlayProfiles({profileId})`: returns only non-secret display data.
  /// - state: the real system VPN status (never fabricated)
  /// - configured: whether a currently valid signed profile is stored
  /// - deviceId: this profile's installed device id, or null when not installed
  /// - devices: authorized peers from the Gate (`discover` + `list_acls`); any
  ///   field the Gate did not report is null, never guessed. No keys, session
  ///   credentials or tokens are ever included.
  func overlayProfiles(profileId: String, completion: @escaping ([String: Any]) -> Void) {
    guard OverlayProfileValidator.isValidProfileId(profileId) else {
      var payload = failurePayload(profileId: profileId, code: "invalid_profile_id",
                                   message: "profileId has invalid characters")
      payload["devices"] = [[String: Any]]()
      deliver(completion, payload)
      return
    }
    workQueue.async { [weak self] in
      guard let self = self else { return }
      var deviceIdValue: Any = NSNull()
      if case .success(let record) = OverlayProfileStore.loadDeviceRecord(profileId: profileId) {
        deviceIdValue = record.deviceId
      }
      let configured = self.hasValidStoredProfile(profileId: profileId)
      let bootstrap: OverlayBootstrap?
      if case .success(let value) = OverlayBootstrapStore.loadBootstrap(profileId: profileId) {
        bootstrap = value
      } else {
        bootstrap = nil
      }
      // Without an installed device identity / valid profile there is no
      // authorized session, so no devices are claimed.
      let installed = (deviceIdValue as? String) ?? ""
      if installed.isEmpty || !configured {
        OverlayVPNManager.shared.status(profileId: profileId) { statusPayload in
          var payload = statusPayload
          payload["configured"] = configured
          payload["deviceId"] = deviceIdValue
          payload["devices"] = [[String: Any]]()
          payload["ok"] = true
          if bootstrap == nil {
            payload["code"] = "bootstrap_missing"
            payload["message"] = "no pre-provisioned overlay bootstrap"
          }
          self.deliver(completion, payload)
        }
        return
      }
      guard let bootstrap = bootstrap else {
        OverlayVPNManager.shared.status(profileId: profileId) { statusPayload in
          var payload = statusPayload
          payload["configured"] = configured
          payload["deviceId"] = deviceIdValue
          payload["devices"] = [[String: Any]]()
          payload["ok"] = true
          payload["code"] = "bootstrap_missing"
          payload["message"] = "no pre-provisioned overlay bootstrap"
          self.deliver(completion, payload)
        }
        return
      }
      let gateUrl = bootstrap.gateUrl

      // `list_acls` needs no session. `discover` needs a fresh heartbeat and
      // the stored session, so it is best-effort; when unavailable, IP/SSH/
      // online stay null.
      self.gate.listAcls(gateUrl: gateUrl) { [weak self] aclsResult in
        guard let self = self else { return }
        let acls: [[String: Any]]?
        switch aclsResult {
        case .success(let list): acls = list
        case .failure: acls = nil
        }
        let finish: ([[String: Any]]?, String?, [String: Any]?) -> Void = { discover, gateWarning, ownPresence in
          let ownId = (deviceIdValue as? String) ?? ""
          var ownProfile: OverlayValidatedProfile?
          if let data = try? OverlayProfileStore.loadProfileData(profileId: profileId).get(),
            let authority = try? OverlayProfileStore.loadAuthorityPublicKey(profileId: profileId).get()
          {
            if case .success(let value) = OverlayProfileValidator.validate(
              data, expectedProfileId: profileId, authorityPublicKey: authority,
              nowMs: OverlayProvisioningSupport.nowMs(),
              localAddresses: OverlayLocalNetworkScanner.localIPv4Addresses())
            {
              ownProfile = value
            }
          }
          let devices = OverlayAuthorizedDeviceList.build(
            discover: discover, acls: acls, ownDeviceId: ownId, ownPresence: ownPresence,
            ownProfile: ownProfile, ownDisplayName: bootstrap.displayName)
          OverlayVPNManager.shared.status(profileId: profileId) { statusPayload in
            var payload = statusPayload
            payload["configured"] = configured
            payload["deviceId"] = deviceIdValue
            payload["devices"] = devices
            payload["ok"] = true
            if let gateWarning = gateWarning {
              payload["code"] = gateWarning
            }
            self.deliver(completion, payload)
          }
        }

        guard let record = try? OverlayProfileStore.loadDeviceRecord(profileId: profileId).get(),
          let session = try? OverlayProfileStore.loadSession(profileId: profileId).get(),
          session.deviceId == record.deviceId,
          session.expiresAtMs > OverlayProvisioningSupport.nowMs()
        else {
          finish(nil, nil, nil)
          return
        }
        self.gate.heartbeatPresence(
          gateUrl: gateUrl, deviceId: record.deviceId, sessionCredential: session.sessionCredential
        ) { [weak self] heartbeatResult in
          guard let self = self else { return }
          switch heartbeatResult {
          case .failure(let error) where error.code == "device_revoked":
            finish(nil, "device_revoked", ["revoked": true, "device_id": record.deviceId])
          case .failure:
            finish(nil, nil, nil)
          case .success(let presence):
            self.gate.discover(
              gateUrl: gateUrl, deviceId: record.deviceId,
              sessionCredential: session.sessionCredential
            ) { discoverResult in
              switch discoverResult {
              case .success(let list):
                finish(list, nil, presence)
              case .failure(let error):
                finish(nil, error.code, presence)
              }
            }
          }
        }
      }
    }
  }

  /// `revokeCurrentProfile({profileId, deviceId})`: only the device that is
  /// installed for this profile on this device can be revoked. Any other
  /// deviceId is rejected. The Gate call is authenticated with the stored
  /// device session (`revoke_device` with target = this device); on success
  /// the local signed profile, session and device identity are deleted and any
  /// running tunnel is stopped, so the authorization is immediately inactive
  /// locally. No secret is returned.
  func revokeCurrentProfile(
    profileId: String,
    deviceId: String,
    completion: @escaping ([String: Any]) -> Void
  ) {
    guard OverlayProfileValidator.isValidProfileId(profileId) else {
      var payload = failurePayload(profileId: profileId, code: "invalid_profile_id",
                                   message: "profileId has invalid characters")
      payload["revoked"] = false
      deliver(completion, payload)
      return
    }
    guard OverlayProfileValidator.isValidToken(deviceId) else {
      var payload = failurePayload(profileId: profileId, code: "invalid_device_id",
                                   message: "deviceId has invalid characters")
      payload["revoked"] = false
      deliver(completion, payload)
      return
    }
    workQueue.async { [weak self] in
      guard let self = self else { return }
      let record: OverlayDeviceRecord
      switch OverlayProfileStore.loadDeviceRecord(profileId: profileId) {
      case .success(let value):
        record = value
      case .failure(let error):
        self.finishRevokeFailure(profileId: profileId, error: error, completion: completion)
        return
      }
      guard record.deviceId == deviceId else {
        self.finishRevokeFailure(
          profileId: profileId,
          error: OverlayProfileError(
            code: "not_own_device",
            message: "revokeCurrentProfile only accepts this profile's installed deviceId"),
          completion: completion)
        return
      }
      let bootstrap: OverlayBootstrap
      switch OverlayBootstrapStore.loadBootstrap(profileId: profileId) {
      case .success(let value):
        bootstrap = value
      case .failure(let error):
        self.finishRevokeFailure(profileId: profileId, error: error, completion: completion)
        return
      }
      self.revokeOnGate(profileId: profileId, record: record, bootstrap: bootstrap, allowRetry: true) {
        [weak self] result in
        guard let self = self else { return }
        switch result {
        case .failure(let error):
          self.finishRevokeFailure(profileId: profileId, error: error, completion: completion)
        case .success:
          self.clearLocalAuthorizationAndStop(profileId: profileId, completion: completion)
        }
      }
    }
  }

  private func revokeOnGate(
    profileId: String,
    record: OverlayDeviceRecord,
    bootstrap: OverlayBootstrap,
    allowRetry: Bool,
    completion: @escaping (Result<Void, OverlayProfileError>) -> Void
  ) {
    // Reuse the stored session if it has life left; otherwise authenticate with
    // the on-device Ed25519 identity (never a secret from Dart).
    let session: OverlayDeviceSession
    switch OverlayProfileStore.loadSession(profileId: profileId) {
    case .success(let existing):
      if existing.deviceId == record.deviceId,
        existing.expiresAtMs > OverlayProvisioningSupport.nowMs()
      {
        session = existing
      } else if allowRetry {
        authenticateFresh(profileId: profileId, record: record, bootstrap: bootstrap) { result in
          switch result {
          case .failure(let error): completion(.failure(error))
          case .success(let fresh):
            self.revokeOnGateWithSession(
              profileId: profileId, record: record, bootstrap: bootstrap, session: fresh,
              allowRetry: false, completion: completion)
          }
        }
        return
      } else {
        completion(.failure(OverlayProfileError(code: "session_expired", message: "device session expired")))
        return
      }
    case .failure:
      if allowRetry {
        authenticateFresh(profileId: profileId, record: record, bootstrap: bootstrap) { result in
          switch result {
          case .failure(let error): completion(.failure(error))
          case .success(let fresh):
            self.revokeOnGateWithSession(
              profileId: profileId, record: record, bootstrap: bootstrap, session: fresh,
              allowRetry: false, completion: completion)
          }
        }
        return
      }
      completion(.failure(OverlayProfileError(code: "session_missing", message: "no device session for revoke")))
      return
    }
    revokeOnGateWithSession(
      profileId: profileId, record: record, bootstrap: bootstrap, session: session,
      allowRetry: allowRetry, completion: completion)
  }

  private func authenticateFresh(
    profileId: String,
    record: OverlayDeviceRecord,
    bootstrap: OverlayBootstrap,
    completion: @escaping (Result<OverlayDeviceSession, OverlayProfileError>) -> Void
  ) {
    gate.beginAuth(gateUrl: bootstrap.gateUrl, deviceId: record.deviceId) { [weak self] challenge in
      guard let self = self else { return }
      switch challenge {
      case .failure(let error):
        completion(.failure(OverlayProfileError(code: error.code, message: error.message)))
      case .success(let nonce):
        guard let signature = OverlayIdentityCrypto.signAuth(
          identity: record.identity, deviceId: record.deviceId, nonce: nonce)
        else {
          completion(.failure(OverlayProfileError(code: "device_identity_invalid", message: "could not sign auth challenge")))
          return
        }
        self.gate.finishAuth(
          gateUrl: bootstrap.gateUrl, deviceId: record.deviceId, signatureB64: signature
        ) { grant in
          switch grant {
          case .success(let session):
            _ = OverlayProfileStore.saveSession(session, profileId: profileId)
            completion(.success(session))
          case .failure(let error):
            completion(.failure(OverlayProfileError(code: error.code, message: error.message)))
          }
        }
      }
    }
  }

  private func revokeOnGateWithSession(
    profileId: String,
    record: OverlayDeviceRecord,
    bootstrap: OverlayBootstrap,
    session: OverlayDeviceSession,
    allowRetry: Bool,
    completion: @escaping (Result<Void, OverlayProfileError>) -> Void
  ) {
    // revoke_device requires a fresh heartbeat (authorize_session only needs
    // the session; heartbeat also refreshes presence for a clean audit trail).
    gate.heartbeat(
      gateUrl: bootstrap.gateUrl, deviceId: record.deviceId, sessionCredential: session.sessionCredential
    ) { [weak self] heartbeat in
      guard let self = self else { return }
      switch heartbeat {
      case .failure(let error) where allowRetry && (error.code == "session_expired" || error.code == "permission_denied"):
        self.authenticateFresh(profileId: profileId, record: record, bootstrap: bootstrap) { fresh in
          switch fresh {
          case .failure(let err): completion(.failure(err))
          case .success(let newSession):
            self.revokeOnGateWithSession(
              profileId: profileId, record: record, bootstrap: bootstrap, session: newSession,
              allowRetry: false, completion: completion)
          }
        }
        return
      case .failure(let error) where error.code == "device_revoked":
        completion(.success(()))
        return
      case .failure(let error):
        completion(.failure(OverlayProfileError(code: error.code, message: error.message)))
        return
      case .success:
        break
      }
      self.gate.revokeDevice(
        gateUrl: bootstrap.gateUrl,
        deviceId: record.deviceId,
        sessionCredential: session.sessionCredential,
        targetDeviceId: record.deviceId
      ) { result in
        switch result {
        case .success:
          completion(.success(()))
        case .failure(let error) where error.code == "device_revoked":
          completion(.success(()))
        case .failure(let error):
          completion(.failure(OverlayProfileError(code: error.code, message: error.message)))
        }
      }
    }
  }

  private func clearLocalAuthorizationAndStop(
    profileId: String,
    completion: @escaping ([String: Any]) -> Void
  ) {
    // Stop the tunnel first so the extension cannot keep using a profile that
    // is about to be deleted; then delete profile, session and device identity.
    OverlayVPNManager.shared.disconnect { [weak self] _ in
      guard let self = self else { return }
      let removal = OverlayProfileStore.removeLocalAuthorization(profileId: profileId)
      OverlayVPNManager.shared.status(profileId: profileId) { statusPayload in
        var payload = statusPayload
        switch removal {
        case .success:
          payload["configured"] = false
          payload["revoked"] = true
          payload["ok"] = true
        case .failure(let error):
          payload["configured"] = self.hasValidStoredProfile(profileId: profileId)
          payload["revoked"] = false
          payload["ok"] = false
          payload["code"] = error.code
          payload["message"] = error.message
        }
        payload["profileId"] = profileId
        self.deliver(completion, payload)
      }
    }
  }

  private func finishRevokeFailure(
    profileId: String,
    error: OverlayProfileError,
    completion: @escaping ([String: Any]) -> Void
  ) {
    var payload = failurePayload(
      profileId: profileId, code: error.code, message: error.message,
      configured: hasValidStoredProfile(profileId: profileId))
    payload["revoked"] = false
    deliver(completion, payload)
  }

  private func finishSuccess(
    profileId: String,
    profile: OverlayValidatedProfile,
    completion: @escaping ([String: Any]) -> Void
  ) {
    // Report the real VPN status after provisioning; never fake connected.
    OverlayVPNManager.shared.status(profileId: profileId) { statusPayload in
      var payload = statusPayload
      payload["configured"] = true
      payload["ok"] = true
      payload["state"] = payload["state"] as? String ?? OverlayConstants.stateDisconnected
      payload["profileId"] = profileId
      payload["expiresAtMs"] = profile.expiresAtMs
      completion(payload)
    }
  }

  private func finishFailure(
    profileId: String,
    error: OverlayProfileError,
    completion: @escaping ([String: Any]) -> Void
  ) {
    let existing = self.hasValidStoredProfile(profileId: profileId)
    deliver(completion, failurePayload(profileId: profileId, code: error.code, message: error.message,
                                       configured: existing))
  }

  private func finishFailure(
    profileId: String,
    error: OverlayGateError,
    completion: @escaping ([String: Any]) -> Void
  ) {
    finishFailure(
      profileId: profileId,
      error: OverlayProfileError(code: error.code, message: error.message),
      completion: completion
    )
  }

  private func failurePayload(
    profileId: String,
    code: String,
    message: String,
    configured: Bool = false
  ) -> [String: Any] {
    var payload = OverlayPayload.state(
      OverlayConstants.stateError, ok: false, code: code, message: message,
      profileId: profileId)
    payload["configured"] = configured
    return payload
  }

  /// Whether a currently valid (unexpired, correctly signed by the pinned
  /// anchor) profile is already stored. Used only to keep `configured`
  /// truthful after a failed refresh.
  func hasValidStoredProfile(profileId: String) -> Bool {
    guard let data = try? OverlayProfileStore.loadProfileData(profileId: profileId).get(),
      let authority = try? OverlayProfileStore.loadAuthorityPublicKey(profileId: profileId).get()
    else {
      return false
    }
    switch OverlayProfileValidator.validate(
      data,
      expectedProfileId: profileId,
      authorityPublicKey: authority,
      nowMs: OverlayProvisioningSupport.nowMs(),
      localAddresses: OverlayLocalNetworkScanner.localIPv4Addresses()
    ) {
    case .success:
      return true
    case .failure:
      return false
    }
  }

  private func deliver(_ completion: @escaping ([String: Any]) -> Void, _ payload: [String: Any]) {
    DispatchQueue.main.async {
      completion(payload)
    }
  }
}
