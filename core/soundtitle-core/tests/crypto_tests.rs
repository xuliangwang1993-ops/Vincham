use base64::{engine::general_purpose::STANDARD, Engine as _};
use soundtitle_core::crypto::{
    AesGcmCryptoVault, CryptoVault, EncryptedVoiceprint, SemanticPasswordHash,
};
use soundtitle_core::error::{SoundTitleError, SoundTitleErrorCode};

const KEY_ID: &str = "voiceprint-key-1";
const AAD: &[u8] = b"device-1:enrollment-context";
const VECTOR: &[u8] = b"voiceprint-vector-bytes";

fn vault() -> AesGcmCryptoVault {
    AesGcmCryptoVault::in_memory(KEY_ID, [0x5a; 32])
}

fn decode(value: &str) -> Result<Vec<u8>, SoundTitleError> {
    STANDARD.decode(value).map_err(|_| SoundTitleError {
        code: SoundTitleErrorCode::InvalidInput,
        message: "test decode failed".to_owned(),
        retryable: false,
    })
}

fn test_failure() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::Internal,
        message: "test assertion failed".to_owned(),
        retryable: false,
    }
}

fn assert_safe_error(error: &SoundTitleError, forbidden: &[&str]) {
    let rendered = format!("{:?}", error);
    for value in forbidden {
        assert!(!error.message.contains(value));
        assert!(!rendered.contains(value));
    }
}

#[test]
fn empty_inputs_are_rejected() -> Result<(), SoundTitleError> {
    let vault = vault();

    assert!(matches!(
        vault.encrypt_voiceprint("", VECTOR, AAD),
        Err(error) if error.code == SoundTitleErrorCode::InvalidInput
    ));
    assert!(matches!(
        vault.encrypt_voiceprint(KEY_ID, &[], AAD),
        Err(error) if error.code == SoundTitleErrorCode::InvalidInput
    ));
    assert!(matches!(
        vault.encrypt_voiceprint(KEY_ID, VECTOR, &[]),
        Err(error) if error.code == SoundTitleErrorCode::InvalidInput
    ));
    assert!(matches!(
        vault.hash_semantic_password(""),
        Err(error) if error.code == SoundTitleErrorCode::InvalidInput
    ));

    let encrypted = vault.encrypt_voiceprint(KEY_ID, VECTOR, AAD)?;
    assert!(matches!(
        vault.verify_voiceprint(&encrypted, &[]),
        Err(error) if error.code == SoundTitleErrorCode::InvalidInput
    ));

    let password_hash = vault.hash_semantic_password("correct-password")?;
    assert!(matches!(
        vault.verify_semantic_password("", &password_hash),
        Err(error) if error.code == SoundTitleErrorCode::InvalidInput
    ));

    Ok(())
}

#[test]
fn normal_encrypt_and_verify_succeeds() -> Result<(), SoundTitleError> {
    let vault = vault();
    let encrypted = vault.encrypt_voiceprint(KEY_ID, VECTOR, AAD)?;

    assert_eq!(encrypted.key_id, KEY_ID);
    assert_eq!(encrypted.algorithm, "AES-256-GCM");
    assert_eq!(encrypted.aad_b64, STANDARD.encode(AAD));
    assert_eq!(decode(&encrypted.nonce_b64)?.len(), 12);
    assert!(decode(&encrypted.ciphertext_b64)?.len() > VECTOR.len());
    assert!(encrypted.created_at_ms >= 0);
    assert!(vault.verify_voiceprint(&encrypted, VECTOR)?);
    assert!(!vault.verify_voiceprint(&encrypted, b"different-vector")?);

    let second = vault.encrypt_voiceprint(KEY_ID, VECTOR, AAD)?;
    assert_ne!(encrypted.nonce_b64, second.nonce_b64);
    assert_ne!(encrypted.ciphertext_b64, second.ciphertext_b64);
    assert!(vault.verify_voiceprint(&second, VECTOR)?);

    Ok(())
}

#[test]
fn different_aad_fails_verification() -> Result<(), SoundTitleError> {
    let vault = vault();
    let mut encrypted = vault.encrypt_voiceprint(KEY_ID, VECTOR, AAD)?;
    encrypted.aad_b64 = STANDARD.encode(b"device-2:different-context");

    assert!(!vault.verify_voiceprint(&encrypted, VECTOR)?);
    Ok(())
}

#[test]
fn tampered_ciphertext_fails_verification() -> Result<(), SoundTitleError> {
    let vault = vault();
    let encrypted = vault.encrypt_voiceprint(KEY_ID, VECTOR, AAD)?;
    let mut ciphertext = decode(&encrypted.ciphertext_b64)?;
    if let Some(last) = ciphertext.last_mut() {
        *last ^= 0x01;
    }
    let mut tampered = encrypted.clone();
    tampered.ciphertext_b64 = STANDARD.encode(ciphertext);

    assert!(!vault.verify_voiceprint(&tampered, VECTOR)?);
    Ok(())
}

#[test]
fn semantic_password_matches_only_correct_value() -> Result<(), SoundTitleError> {
    let vault = vault();
    let hash = vault.hash_semantic_password("correct horse battery staple")?;

    assert_eq!(hash.algorithm, "scrypt");
    assert_eq!(hash.n, 32768);
    assert_eq!(hash.r, 8);
    assert_eq!(hash.p, 1);
    assert_eq!(decode(&hash.salt_b64)?.len(), 16);
    assert_eq!(decode(&hash.hash_b64)?.len(), 32);
    assert!(vault.verify_semantic_password("correct horse battery staple", &hash)?);
    assert!(!vault.verify_semantic_password("wrong password", &hash)?);

    Ok(())
}

#[test]
fn semantic_password_uses_unique_salts() -> Result<(), SoundTitleError> {
    let vault = vault();
    let first = vault.hash_semantic_password("same-password")?;
    let second = vault.hash_semantic_password("same-password")?;

    assert_ne!(first.salt_b64, second.salt_b64);
    assert_ne!(first.hash_b64, second.hash_b64);
    assert!(vault.verify_semantic_password("same-password", &first)?);
    assert!(vault.verify_semantic_password("same-password", &second)?);

    Ok(())
}

#[test]
fn errors_do_not_contain_sensitive_values() -> Result<(), SoundTitleError> {
    let vault = vault();
    let sensitive_key_id = "sensitive-key-id-7319";
    let sensitive_vector = b"sensitive-vector-8426";
    let sensitive_aad = b"sensitive-aad-9537";
    let sensitive_password = "sensitive-password-1648";

    let missing_error =
        match vault.encrypt_voiceprint(sensitive_key_id, sensitive_vector, sensitive_aad) {
            Ok(_) => return Err(test_failure()),
            Err(error) => error,
        };
    assert_safe_error(
        &missing_error,
        &[
            sensitive_key_id,
            "sensitive-vector-8426",
            "sensitive-aad-9537",
        ],
    );

    let malformed = EncryptedVoiceprint {
        key_id: sensitive_key_id.to_owned(),
        nonce_b64: "not-valid-base64".to_owned(),
        ciphertext_b64: STANDARD.encode(b"ciphertext"),
        aad_b64: STANDARD.encode(sensitive_aad),
        algorithm: "AES-256-GCM".to_owned(),
        created_at_ms: 0,
    };
    let malformed_error = match vault.verify_voiceprint(&malformed, sensitive_vector) {
        Ok(_) => return Err(test_failure()),
        Err(error) => error,
    };
    assert_safe_error(
        &malformed_error,
        &[
            sensitive_key_id,
            "sensitive-vector-8426",
            "sensitive-aad-9537",
        ],
    );

    let invalid_hash = SemanticPasswordHash {
        salt_b64: STANDARD.encode(b"short"),
        hash_b64: STANDARD.encode([0u8; 32]),
        n: 32768,
        r: 8,
        p: 1,
        algorithm: "scrypt".to_owned(),
    };
    let password_error = match vault.verify_semantic_password(sensitive_password, &invalid_hash) {
        Ok(_) => return Err(test_failure()),
        Err(error) => error,
    };
    assert_safe_error(&password_error, &[sensitive_password]);

    Ok(())
}
