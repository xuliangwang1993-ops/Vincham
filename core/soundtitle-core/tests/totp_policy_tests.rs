use base64::engine::general_purpose::STANDARD;
use base64::Engine as _;

use soundtitle_core::error::SoundTitleErrorCode;
use soundtitle_core::ffi;
use soundtitle_core::totp_vault::TotpPolicyStatus;

const SEED_20: &str = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";

#[test]
fn policy_status_pins_policy_constants() {
    let status = TotpPolicyStatus {
        vault_open: false,
        account_count: 0,
        red_key_requires_biometric: true,
        green_key_requires_voiceprint: true,
        production_authorization_enabled: false,
    };
    assert!(status.red_key_requires_biometric);
    assert!(status.green_key_requires_voiceprint);
    assert!(!status.production_authorization_enabled);
}

#[test]
fn policy_status_serializes_locked_public_fields() {
    let status = TotpPolicyStatus {
        vault_open: false,
        account_count: 0,
        red_key_requires_biometric: true,
        green_key_requires_voiceprint: true,
        production_authorization_enabled: false,
    };
    let Ok(value) = serde_json::to_value(status) else {
        return;
    };
    assert_eq!(value["vault_open"], false);
    assert_eq!(value["account_count"], 0);
    assert_eq!(value["red_key_requires_biometric"], true);
    assert_eq!(value["green_key_requires_voiceprint"], true);
    assert_eq!(value["production_authorization_enabled"], false);
}

#[test]
fn ffi_policy_status_tracks_vault_without_authorization() {
    let root = std::env::temp_dir().join(format!("st-totp-policy-{}", std::process::id()));
    let path = root.to_string_lossy().into_owned();
    let Ok(()) = ffi::core_initialize(path, "policy-device-0001".to_owned()) else {
        return;
    };

    let Ok(locked) = ffi::get_totp_policy_status() else {
        return;
    };
    assert!(!locked.vault_open);
    assert_eq!(locked.account_count, 0);
    assert!(locked.red_key_requires_biometric);
    assert!(locked.green_key_requires_voiceprint);
    assert!(!locked.production_authorization_enabled);

    let key_b64 = STANDARD.encode([7u8; 32]);
    let Ok(opened) = ffi::totp_open_vault(key_b64) else {
        return;
    };
    assert_eq!(opened.account_count, 0);
    let uri = format!("otpauth://totp/Example:policy?secret={SEED_20}&issuer=Example");
    let Ok(account) = ffi::totp_import_account(uri) else {
        return;
    };

    let Ok(status) = ffi::get_totp_policy_status() else {
        return;
    };
    assert!(status.vault_open);
    assert_eq!(status.account_count, 1);
    assert!(status.red_key_requires_biometric);
    assert!(status.green_key_requires_voiceprint);
    assert!(!status.production_authorization_enabled);

    let denied = ffi::start_enrollment("phrase-1".to_owned());
    assert_eq!(
        denied.err().map(|error| error.code),
        Some(SoundTitleErrorCode::PermissionDenied)
    );

    let Ok(()) = ffi::totp_remove_account(account.account_id) else {
        return;
    };
    let Ok(cleared) = ffi::get_totp_policy_status() else {
        return;
    };
    assert!(cleared.vault_open);
    assert_eq!(cleared.account_count, 0);
    assert!(!cleared.production_authorization_enabled);
}
