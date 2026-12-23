//! TOTP (RFC 6238) accounts and read-aloud checking of the code on screen.
//! Not exposed over FFI: secrets need Keychain/Keystore storage first.

use hmac::{Hmac, Mac};
use sha1::Sha1;
use sha2::{Sha256, Sha512};
use zeroize::Zeroizing;

use crate::error::{SoundTitleError, SoundTitleErrorCode};

const MIN_SECRET_BYTES: usize = 10;
const MAX_SECRET_BYTES: usize = 128;
const MAX_URI_BYTES: usize = 2048;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OtpAlgorithm {
    Sha1,
    Sha256,
    Sha512,
}

impl OtpAlgorithm {
    pub(crate) fn name(self) -> &'static str {
        match self {
            Self::Sha1 => "SHA1",
            Self::Sha256 => "SHA256",
            Self::Sha512 => "SHA512",
        }
    }

    pub(crate) fn from_name(name: &str) -> Option<Self> {
        match name {
            "SHA1" => Some(Self::Sha1),
            "SHA256" => Some(Self::Sha256),
            "SHA512" => Some(Self::Sha512),
            _ => None,
        }
    }
}

pub struct TotpAccount {
    pub(crate) issuer: String,
    pub(crate) label: String,
    pub(crate) secret: Zeroizing<Vec<u8>>,
    pub(crate) algorithm: OtpAlgorithm,
    pub(crate) digits: u32,
    pub(crate) period_ms: i64,
}

impl std::fmt::Debug for TotpAccount {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("TotpAccount([redacted])")
    }
}

impl TotpAccount {
    /// Rebuilds an account from stored fields, applying the same limits as the parser.
    pub(crate) fn from_parts(
        issuer: String,
        label: String,
        secret: Zeroizing<Vec<u8>>,
        algorithm: OtpAlgorithm,
        digits: u32,
        period_ms: i64,
    ) -> Result<Self, SoundTitleError> {
        if !(MIN_SECRET_BYTES..=MAX_SECRET_BYTES).contains(&secret.len()) {
            return Err(invalid("otp secret has an unsupported length"));
        }
        if !(6..=8).contains(&digits) {
            return Err(invalid("invalid otp digits"));
        }
        if !(1_000..=300_000).contains(&period_ms) || period_ms % 1_000 != 0 {
            return Err(invalid("invalid otp period"));
        }
        Ok(Self {
            issuer,
            label,
            secret,
            algorithm,
            digits,
            period_ms,
        })
    }

    /// Parses the `otpauth://totp/...` text found in a website's setup QR code.
    pub fn from_otpauth_uri(uri: &str) -> Result<Self, SoundTitleError> {
        const PREFIX: &str = "otpauth://totp/";
        if uri.len() > MAX_URI_BYTES {
            return Err(invalid("otpauth uri is too long"));
        }
        let rest = match uri.get(..PREFIX.len()) {
            Some(head) if head.eq_ignore_ascii_case(PREFIX) => &uri[PREFIX.len()..],
            _ => return Err(invalid("unsupported otpauth uri")),
        };
        let (path, query) = rest
            .split_once('?')
            .ok_or_else(|| invalid("otpauth uri has no secret"))?;

        let path = percent_decode(path)?;
        let (mut issuer, label) = match path.split_once(':') {
            Some((issuer, label)) => (issuer.trim().to_owned(), label.trim().to_owned()),
            None => (String::new(), path.trim().to_owned()),
        };
        let mut secret = None;
        let mut algorithm = OtpAlgorithm::Sha1;
        let mut digits = 6;
        let mut period_s = 30;
        for pair in query.split('&') {
            let (key, value) = pair.split_once('=').unwrap_or((pair, ""));
            match key.to_ascii_lowercase().as_str() {
                "secret" => {
                    let decoded = Zeroizing::new(percent_decode(value)?);
                    if secret.replace(base32_decode(&decoded)?).is_some() {
                        return Err(invalid("otpauth uri repeats the secret"));
                    }
                }
                "issuer" => issuer = percent_decode(&value.replace('+', " "))?,
                "algorithm" => {
                    algorithm = match value.to_ascii_uppercase().as_str() {
                        "SHA1" => OtpAlgorithm::Sha1,
                        "SHA256" => OtpAlgorithm::Sha256,
                        "SHA512" => OtpAlgorithm::Sha512,
                        _ => return Err(invalid("unsupported otp algorithm")),
                    }
                }
                "digits" => digits = value.parse().map_err(|_| invalid("invalid otp digits"))?,
                "period" => period_s = value.parse().map_err(|_| invalid("invalid otp period"))?,
                _ => {}
            }
        }
        let secret = secret.ok_or_else(|| invalid("otpauth uri has no secret"))?;
        if !(MIN_SECRET_BYTES..=MAX_SECRET_BYTES).contains(&secret.len()) {
            return Err(invalid("otp secret has an unsupported length"));
        }
        if !(6..=8).contains(&digits) {
            return Err(invalid("invalid otp digits"));
        }
        if !(1..=300).contains(&period_s) {
            return Err(invalid("invalid otp period"));
        }
        Ok(Self {
            issuer,
            label,
            secret,
            algorithm,
            digits,
            period_ms: i64::from(period_s) * 1000,
        })
    }

    pub fn issuer(&self) -> &str {
        &self.issuer
    }

    pub fn label(&self) -> &str {
        &self.label
    }

    pub fn code_at(&self, now_ms: i64) -> Result<Zeroizing<String>, SoundTitleError> {
        self.code_for_step(self.step(now_ms)?)
    }

    fn step(&self, now_ms: i64) -> Result<i64, SoundTitleError> {
        if now_ms < 0 {
            return Err(invalid("invalid clock value"));
        }
        Ok(now_ms / self.period_ms)
    }

    fn code_for_step(&self, step: i64) -> Result<Zeroizing<String>, SoundTitleError> {
        let counter = step.to_be_bytes();
        let mac = Zeroizing::new(match self.algorithm {
            OtpAlgorithm::Sha1 => {
                let mut mac =
                    Hmac::<Sha1>::new_from_slice(&self.secret).map_err(|_| crypto_failed())?;
                mac.update(&counter);
                mac.finalize().into_bytes().to_vec()
            }
            OtpAlgorithm::Sha256 => {
                let mut mac =
                    Hmac::<Sha256>::new_from_slice(&self.secret).map_err(|_| crypto_failed())?;
                mac.update(&counter);
                mac.finalize().into_bytes().to_vec()
            }
            OtpAlgorithm::Sha512 => {
                let mut mac =
                    Hmac::<Sha512>::new_from_slice(&self.secret).map_err(|_| crypto_failed())?;
                mac.update(&counter);
                mac.finalize().into_bytes().to_vec()
            }
        });
        // RFC 4226 dynamic truncation.
        let offset = usize::from(mac.last().ok_or_else(crypto_failed)? & 0x0f);
        let word = mac.get(offset..offset + 4).ok_or_else(crypto_failed)?;
        let value = word
            .iter()
            .fold(0u32, |acc, byte| (acc << 8) | u32::from(*byte))
            & 0x7fff_ffff;
        let code = value % 10u32.pow(self.digits);
        Ok(Zeroizing::new(format!(
            "{code:0width$}",
            width = self.digits as usize
        )))
    }
}

pub struct DisplayedCode {
    pub code: Zeroizing<String>,
    pub remaining_ms: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ReadProgress {
    /// Digits read correctly so far.
    Matched(usize),
    Complete,
    /// Wrong digit. Reading starts again from the first digit.
    Mismatch,
    /// The code rolled over. Show the new one before reading again.
    Expired,
}

struct Reading {
    code: Zeroizing<String>,
    step: i64,
    matched: usize,
}

/// Checks spoken digits against the code shown on screen.
///
/// Per-digit feedback reveals the code, so only use this while the code is
/// visible. A match proves someone read the screen, not who they are: pair it
/// with Face ID or a voiceprint before authorizing anything.
pub struct TotpReader {
    account: TotpAccount,
    last_used_step: Option<i64>,
    reading: Option<Reading>,
}

impl TotpReader {
    pub fn new(account: TotpAccount) -> Self {
        Self::with_last_used_step(account, None)
    }

    /// Restores the spent-code marker a previous process already recorded.
    pub fn with_last_used_step(account: TotpAccount, last_used_step: Option<i64>) -> Self {
        Self {
            account,
            last_used_step,
            reading: None,
        }
    }

    pub fn last_used_step(&self) -> Option<i64> {
        self.last_used_step
    }

    /// Returns the code to show and starts a fresh reading. Each code completes once.
    pub fn show(&mut self, now_ms: i64) -> Result<DisplayedCode, SoundTitleError> {
        self.reading = None;
        let step = self.account.step(now_ms)?;
        if self.last_used_step.is_some_and(|used| step <= used) {
            return Err(SoundTitleError {
                code: SoundTitleErrorCode::ChallengeReplay,
                message: "code already used, wait for the next one".to_owned(),
                retryable: true,
            });
        }
        let code = self.account.code_for_step(step)?;
        self.reading = Some(Reading {
            code: code.clone(),
            step,
            matched: 0,
        });
        Ok(DisplayedCode {
            code,
            remaining_ms: self.account.period_ms - now_ms % self.account.period_ms,
        })
    }

    pub fn hear(&mut self, digit: u8, now_ms: i64) -> Result<ReadProgress, SoundTitleError> {
        if digit > 9 {
            return Err(invalid("invalid spoken digit"));
        }
        let step = self.account.step(now_ms)?;
        let reading = self
            .reading
            .as_mut()
            .ok_or_else(|| invalid("no code is being read"))?;
        if step != reading.step {
            self.reading = None;
            return Ok(ReadProgress::Expired);
        }
        if reading.code.as_bytes().get(reading.matched) != Some(&(b'0' + digit)) {
            reading.matched = 0;
            return Ok(ReadProgress::Mismatch);
        }
        reading.matched += 1;
        if reading.matched < reading.code.len() {
            return Ok(ReadProgress::Matched(reading.matched));
        }
        self.last_used_step = Some(step);
        self.reading = None;
        Ok(ReadProgress::Complete)
    }
}

fn base32_decode(text: &str) -> Result<Zeroizing<Vec<u8>>, SoundTitleError> {
    // Full capacity up front, so no partial secret is left behind by a realloc.
    let mut out = Zeroizing::new(Vec::with_capacity(text.len()));
    let mut buffer = 0u32;
    let mut bits = 0;
    for byte in text.trim_end_matches('=').bytes() {
        let value = match byte.to_ascii_uppercase() {
            letter @ b'A'..=b'Z' => letter - b'A',
            number @ b'2'..=b'7' => number - b'2' + 26,
            b' ' | b'-' => continue,
            _ => return Err(invalid("otp secret is not base32")),
        };
        buffer = (buffer << 5) | u32::from(value);
        bits += 5;
        if bits >= 8 {
            bits -= 8;
            out.push((buffer >> bits) as u8);
            buffer &= (1 << bits) - 1;
        }
    }
    Ok(out)
}

fn percent_decode(text: &str) -> Result<String, SoundTitleError> {
    let mut out = Vec::with_capacity(text.len());
    let mut bytes = text.bytes();
    while let Some(byte) = bytes.next() {
        if byte != b'%' {
            out.push(byte);
            continue;
        }
        let hex = |digit: Option<u8>| digit.and_then(|d| char::from(d).to_digit(16));
        match (hex(bytes.next()), hex(bytes.next())) {
            (Some(high), Some(low)) => out.push((high * 16 + low) as u8),
            _ => return Err(invalid("otpauth uri has invalid encoding")),
        }
    }
    String::from_utf8(out).map_err(|_| invalid("otpauth uri has invalid encoding"))
}

fn invalid(message: &str) -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::InvalidInput,
        message: message.to_owned(),
        retryable: false,
    }
}

fn crypto_failed() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::CryptoFailure,
        message: "one-time code could not be generated".to_owned(),
        retryable: false,
    }
}
