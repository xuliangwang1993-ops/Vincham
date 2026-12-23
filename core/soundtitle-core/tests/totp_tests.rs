use soundtitle_core::error::{SoundTitleError, SoundTitleErrorCode};
use soundtitle_core::totp::{ReadProgress, TotpAccount, TotpReader};

type TestResult = Result<(), SoundTitleError>;

// Base32 of the RFC 6238 seeds "1234567890..." at 20, 32 and 64 bytes.
const SEED_20: &str = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
const SEED_32: &str = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA";
const SEED_64: &str = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNA";

fn account(query: &str) -> Result<TotpAccount, SoundTitleError> {
    TotpAccount::from_otpauth_uri(&format!("otpauth://totp/Example:me?{query}"))
}

fn reader() -> Result<TotpReader, SoundTitleError> {
    Ok(TotpReader::new(account(&format!("secret={SEED_20}"))?))
}

fn read(reader: &mut TotpReader, code: &str, now_ms: i64) -> Result<ReadProgress, SoundTitleError> {
    let mut last = ReadProgress::Matched(0);
    for byte in code.bytes() {
        last = reader.hear(byte - b'0', now_ms)?;
    }
    Ok(last)
}

#[test]
fn matches_every_rfc_6238_vector() -> TestResult {
    let times = [
        59,
        1111111109,
        1111111111,
        1234567890,
        2000000000,
        20000000000i64,
    ];
    let table = [
        (
            "SHA1",
            SEED_20,
            [
                "94287082", "07081804", "14050471", "89005924", "69279037", "65353130",
            ],
        ),
        (
            "SHA256",
            SEED_32,
            [
                "46119246", "68084774", "67062674", "91819424", "90698825", "77737706",
            ],
        ),
        (
            "SHA512",
            SEED_64,
            [
                "90693936", "25091201", "99943326", "93441116", "38618901", "47863826",
            ],
        ),
    ];
    for (algorithm, seed, codes) in table {
        let account = account(&format!("secret={seed}&algorithm={algorithm}&digits=8"))?;
        for (time, code) in times.iter().zip(codes) {
            assert_eq!(
                account.code_at(time * 1000)?.as_str(),
                code,
                "{algorithm} {time}"
            );
        }
    }
    Ok(())
}

#[test]
fn defaults_to_six_digits_and_thirty_seconds() -> TestResult {
    let account = account(&format!("secret={SEED_20}"))?;
    assert_eq!(account.code_at(59_999)?.as_str(), "287082");
    assert_eq!(account.code_at(30_000)?.as_str(), "287082");
    assert_ne!(account.code_at(60_000)?.as_str(), "287082");
    // A leading zero must survive.
    assert_eq!(account.code_at(1_111_111_109_000)?.as_str(), "081804");
    Ok(())
}

#[test]
fn reads_real_world_uri_variants() -> TestResult {
    let parsed = TotpAccount::from_otpauth_uri(
        "OTPAUTH://totp/%E7%A4%BA%E4%BE%8B:me%2Bwork%40example.com?secret=gezd%20gnbv-gy3tqojqgezdgnbvgy3tqojq%3D%3D&issuer=My+Site&image=x",
    )?;
    assert_eq!(parsed.issuer(), "My Site");
    assert_eq!(parsed.label(), "me+work@example.com");
    assert_eq!(parsed.code_at(59_000)?.as_str(), "287082");

    let plain = TotpAccount::from_otpauth_uri(&format!("otpauth://totp/me?secret={SEED_20}"))?;
    assert_eq!((plain.issuer(), plain.label()), ("", "me"));
    Ok(())
}

#[test]
fn rejects_bad_uris_without_leaking_the_secret() {
    let long = "A".repeat(3000);
    for uri in [
        "".to_owned(),
        "https://example.com".to_owned(),
        "otpauth://totp/示".to_owned(),
        format!("otpauth://hotp/me?secret={SEED_20}&counter=1"),
        "otpauth://totp/me".to_owned(),
        "otpauth://totp/me?issuer=x".to_owned(),
        "otpauth://totp/me?secret=".to_owned(),
        "otpauth://totp/me?secret=GEZDGNBV".to_owned(),
        "otpauth://totp/me?secret=GEZDGNBVGY3TQ0J1".to_owned(),
        format!("otpauth://totp/me?secret={long}"),
        format!("otpauth://totp/%zz?secret={SEED_20}"),
        format!("otpauth://totp/me%4?secret={SEED_20}"),
        format!("otpauth://totp/me?secret={SEED_20}&secret={SEED_20}"),
        format!("otpauth://totp/me?secret={SEED_20}&algorithm=MD5"),
        format!("otpauth://totp/me?secret={SEED_20}&digits=5"),
        format!("otpauth://totp/me?secret={SEED_20}&digits=99999999999"),
        format!("otpauth://totp/me?secret={SEED_20}&period=0"),
        format!("otpauth://totp/me?secret={SEED_20}&period=-30"),
    ] {
        let error = TotpAccount::from_otpauth_uri(&uri).err();
        assert_eq!(
            error.as_ref().map(|error| &error.code),
            Some(&SoundTitleErrorCode::InvalidInput),
            "{uri}"
        );
        assert!(error.is_some_and(|error| !error.message.contains("GEZDGNBV")));
    }
}

#[test]
fn debug_output_is_redacted() -> TestResult {
    let account = account(&format!("secret={SEED_20}"))?;
    assert_eq!(format!("{account:?}"), "TotpAccount([redacted])");
    Ok(())
}

#[test]
fn correct_reading_completes_exactly_once_per_code() -> TestResult {
    let mut reader = reader()?;
    let shown = reader.show(59_000)?;
    assert_eq!(shown.code.as_str(), "287082");
    assert_eq!(shown.remaining_ms, 1_000);
    assert_eq!(reader.hear(2, 59_000)?, ReadProgress::Matched(1));
    assert_eq!(read(&mut reader, "87082", 59_500)?, ReadProgress::Complete);

    assert!(reader.hear(2, 59_600).is_err());
    let replay = reader.show(59_700).map(|_| ()).map_err(|error| error.code);
    assert_eq!(replay, Err(SoundTitleErrorCode::ChallengeReplay));
    // Winding the clock back does not reopen an older code.
    assert!(reader.show(10_000).is_err());
    assert_ne!(reader.show(60_000)?.code.as_str(), "287082");
    Ok(())
}

#[test]
fn wrong_digit_restarts_from_the_first_digit() -> TestResult {
    let mut reader = reader()?;
    reader.show(30_000)?;
    assert_eq!(read(&mut reader, "2871", 31_000)?, ReadProgress::Mismatch);
    // The remaining digits alone must not finish the code.
    assert_ne!(read(&mut reader, "082", 32_000)?, ReadProgress::Complete);
    reader.show(33_000)?;
    assert_eq!(read(&mut reader, "287082", 34_000)?, ReadProgress::Complete);
    Ok(())
}

#[test]
fn rollover_mid_reading_expires_the_code() -> TestResult {
    let mut reader = reader()?;
    reader.show(59_000)?;
    assert_eq!(
        read(&mut reader, "28708", 59_900)?,
        ReadProgress::Matched(5)
    );
    assert_eq!(reader.hear(2, 60_000)?, ReadProgress::Expired);
    assert!(reader.hear(2, 60_100).is_err());
    Ok(())
}

#[test]
fn rejects_invalid_digits_and_clocks() -> TestResult {
    let mut reader = reader()?;
    assert!(reader.hear(1, 0).is_err());
    assert!(reader.show(-1).is_err());
    reader.show(0)?;
    assert!(reader.hear(10, 0).is_err());
    Ok(())
}
