//! Trusted native audio capture session, acoustic feature extraction, and sample metadata store.
//!
//! Enforces the Trusted Capture Bridge Contract v1 (`docs/capture-bridge.md`):
//! - Session IDs are generated inside Rust Core via `OsRng` and never accepted from UI.
//! - Every 48 kHz mono 10 ms PCM16LE frame passes through `PcmEchoGate::classify_frame`.
//! - Only `FrameDisposition::VoiceprintEligible` frames contribute to the voiceprint embedding.
//! - `SemanticOnly` frames trigger semantic interrupt without contributing to voiceprint features.
//! - `Discard` frames contribute to no credential.
//! - Raw PCM is zeroized immediately after frame processing and is never persisted.

use std::f64::consts::PI;
use std::path::Path;

use base64::engine::general_purpose::STANDARD;
use base64::Engine as _;
use rand::rngs::OsRng;
use rand::RngCore;
use rusqlite::{params, Connection};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use zeroize::{Zeroize, Zeroizing};

use crate::echo_gate::{EchoGate, EchoGateFrame, EchoGateResult, FrameDisposition, PcmEchoGate};
use crate::error::{SoundTitleError, SoundTitleErrorCode};

pub const CAPTURE_SAMPLE_RATE_HZ: u32 = 48_000;
pub const CAPTURE_QUANTIZATION_BITS: u16 = 16;
pub const FRAME_DURATION_S: f64 = 0.010;
pub const EMBEDDING_DIM: usize = 64;
pub const EMBEDDING_VERSION: &str = "st-acoustic-v1";
/// Minimum voiced speech frames required for a valid enrollment capture (50 frames = 0.50 s).
pub const MIN_ELIGIBLE_FRAMES: u32 = 50;

const BAND_FREQS_HZ: [f64; 16] = [
    120.0, 180.0, 260.0, 360.0, 500.0, 680.0, 920.0, 1240.0, 1660.0, 2200.0, 2900.0, 3800.0,
    4800.0, 5800.0, 6800.0, 7600.0,
];

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct VadSummary {
    pub total_frames: u32,
    pub voiced_frames: u32,
    pub voiceprint_eligible_frames: u32,
    pub semantic_only_frames: u32,
    pub discarded_frames: u32,
    pub voiced_ratio: f64,
    pub passed: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct VoiceSampleRecord {
    pub embedding: Vec<f32>,
    pub embedding_version: String,
    pub duration_s: f64,
    pub voiced_s: f64,
    pub snr_db: f64,
    pub source: String,
    pub prompt_id: String,
    pub original_sample_rate_hz: u32,
    pub quantization_bits: u16,
    pub vad_result: VadSummary,
    pub captured_at_ms: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FinalizedCapture {
    pub session_id: String,
    pub sample: VoiceSampleRecord,
    pub echo_clean: bool,
    pub voice_verified: bool,
    pub vector_sha256: String,
}

/// Internal capture output including the zeroizing base64 voiceprint vector.
pub struct FinalizedCaptureWithVector {
    pub summary: FinalizedCapture,
    pub vector_b64: Zeroizing<String>,
}

pub struct TrustedCaptureSession {
    session_id: String,
    source: String,
    prompt_id: String,
    original_sample_rate_hz: u32,
    quantization_bits: u16,
    echo_gate: PcmEchoGate,
    total_frames: u32,
    voiced_frames: u32,
    voiceprint_eligible_frames: u32,
    semantic_only_frames: u32,
    discarded_frames: u32,
    echo_contaminated_frames: u32,
    voiced_power_sum: f64,
    noise_power_sum: f64,
    noise_frames: u32,
    band_sum: [f64; 16],
    band_sq_sum: [f64; 16],
    band_delta_sum: [f64; 16],
    prev_band: Option<[f64; 16]>,
    extra_sum: [f64; 16],
    aborted: bool,
}

impl Drop for TrustedCaptureSession {
    fn drop(&mut self) {
        self.band_sum.zeroize();
        self.band_sq_sum.zeroize();
        self.band_delta_sum.zeroize();
        if let Some(prev) = self.prev_band.as_mut() {
            prev.zeroize();
        }
        self.extra_sum.zeroize();
    }
}

impl TrustedCaptureSession {
    pub fn start(
        source: impl Into<String>,
        prompt_id: impl Into<String>,
        original_sample_rate_hz: u32,
        quantization_bits: u16,
    ) -> Result<Self, SoundTitleError> {
        let source = source.into();
        let prompt_id = prompt_id.into();
        if source.trim().is_empty() || prompt_id.trim().is_empty() {
            return Err(invalid_capture(
                "capture source and prompt_id must not be empty",
            ));
        }
        if original_sample_rate_hz == 0 || quantization_bits == 0 {
            return Err(invalid_capture("invalid audio capture format metadata"));
        }
        let session_id = generate_session_id()?;
        let echo_gate = PcmEchoGate::new(session_id.clone())?;
        Ok(Self {
            session_id,
            source,
            prompt_id,
            original_sample_rate_hz,
            quantization_bits,
            echo_gate,
            total_frames: 0,
            voiced_frames: 0,
            voiceprint_eligible_frames: 0,
            semantic_only_frames: 0,
            discarded_frames: 0,
            echo_contaminated_frames: 0,
            voiced_power_sum: 0.0,
            noise_power_sum: 0.0,
            noise_frames: 0,
            band_sum: [0.0; 16],
            band_sq_sum: [0.0; 16],
            band_delta_sum: [0.0; 16],
            prev_band: None,
            extra_sum: [0.0; 16],
            aborted: false,
        })
    }

    pub fn session_id(&self) -> &str {
        &self.session_id
    }

    pub fn prompt_id(&self) -> &str {
        &self.prompt_id
    }

    pub fn source(&self) -> &str {
        &self.source
    }

    pub fn ingest_frame(
        &mut self,
        frame: EchoGateFrame,
    ) -> Result<EchoGateResult, SoundTitleError> {
        if self.aborted {
            return Err(invalid_capture("capture session has been aborted"));
        }

        let pcm_b64 = Zeroizing::new(frame.pcm16le_b64.clone());
        let speech_probability = frame.speech_probability;
        let result = match self.echo_gate.classify_frame(frame) {
            Ok(res) => res,
            Err(err) => {
                // Non-monotonic timestamps, session mismatch, or invalid frames abort the round.
                self.aborted = true;
                return Err(err);
            }
        };

        let samples = decode_pcm16le(pcm_b64.as_str())?;
        let frame_power = mean_square(&samples);
        self.total_frames = self.total_frames.saturating_add(1);

        match result.disposition {
            FrameDisposition::VoiceprintEligible => {
                self.voiced_frames = self.voiced_frames.saturating_add(1);
                self.voiceprint_eligible_frames = self.voiceprint_eligible_frames.saturating_add(1);
                self.voiced_power_sum += frame_power;
                self.accumulate_voiceprint_features(&samples, frame_power);
            }
            FrameDisposition::SemanticOnly => {
                if speech_probability >= 0.6 {
                    self.voiced_frames = self.voiced_frames.saturating_add(1);
                    self.voiced_power_sum += frame_power;
                }
                self.semantic_only_frames = self.semantic_only_frames.saturating_add(1);
            }
            FrameDisposition::Discard => {
                self.discarded_frames = self.discarded_frames.saturating_add(1);
                if result.reason == "echo_contamination" {
                    self.echo_contaminated_frames = self.echo_contaminated_frames.saturating_add(1);
                } else {
                    self.noise_power_sum += frame_power;
                    self.noise_frames = self.noise_frames.saturating_add(1);
                }
            }
        }

        Ok(result)
    }

    pub fn finalize(
        mut self,
        captured_at_ms: i64,
    ) -> Result<FinalizedCaptureWithVector, SoundTitleError> {
        if self.aborted {
            return Err(invalid_capture("capture session was aborted"));
        }
        if self.total_frames == 0 {
            return Err(invalid_capture("capture session received no audio frames"));
        }
        if self.echo_contaminated_frames > 0
            && self.voiceprint_eligible_frames < MIN_ELIGIBLE_FRAMES
        {
            return Err(SoundTitleError {
                code: SoundTitleErrorCode::EchoContamination,
                message: "echo contamination prevented voiceprint capture".to_owned(),
                retryable: true,
            });
        }
        if self.voiceprint_eligible_frames < MIN_ELIGIBLE_FRAMES {
            return Err(SoundTitleError {
                code: SoundTitleErrorCode::VoiceRejected,
                message: "insufficient voiceprint-eligible speech frames".to_owned(),
                retryable: true,
            });
        }

        let embedding = self.build_embedding();
        let raw_bytes = Zeroizing::new(encode_f32_le(&embedding));
        let vector_b64 = Zeroizing::new(STANDARD.encode(raw_bytes.as_slice()));
        let vector_sha256 = sha256_hex(raw_bytes.as_slice());

        let duration_s = f64::from(self.total_frames) * FRAME_DURATION_S;
        let voiced_s = f64::from(self.voiced_frames) * FRAME_DURATION_S;
        let voiced_ratio = f64::from(self.voiced_frames) / f64::from(self.total_frames);
        let snr_db = self.compute_snr_db();
        let echo_clean = self.echo_contaminated_frames == 0;
        let vad_passed =
            self.voiceprint_eligible_frames >= MIN_ELIGIBLE_FRAMES && voiced_ratio > 0.0;

        let sample = VoiceSampleRecord {
            embedding,
            embedding_version: EMBEDDING_VERSION.to_owned(),
            duration_s,
            voiced_s,
            snr_db,
            source: self.source.clone(),
            prompt_id: self.prompt_id.clone(),
            original_sample_rate_hz: self.original_sample_rate_hz,
            quantization_bits: self.quantization_bits,
            vad_result: VadSummary {
                total_frames: self.total_frames,
                voiced_frames: self.voiced_frames,
                voiceprint_eligible_frames: self.voiceprint_eligible_frames,
                semantic_only_frames: self.semantic_only_frames,
                discarded_frames: self.discarded_frames,
                voiced_ratio,
                passed: vad_passed,
            },
            captured_at_ms,
        };

        self.aborted = true;
        Ok(FinalizedCaptureWithVector {
            summary: FinalizedCapture {
                session_id: self.session_id.clone(),
                sample,
                echo_clean,
                voice_verified: vad_passed && echo_clean,
                vector_sha256,
            },
            vector_b64,
        })
    }

    fn accumulate_voiceprint_features(&mut self, samples: &[f64], frame_power: f64) {
        let mut bands = [0.0_f64; 16];
        let mut weighted_freq = 0.0_f64;
        let mut total_energy = 0.0_f64;

        for (idx, &freq_hz) in BAND_FREQS_HZ.iter().enumerate() {
            let energy = goertzel_energy(samples, freq_hz, f64::from(CAPTURE_SAMPLE_RATE_HZ));
            let log_e = (energy + 1e-12).ln();
            bands[idx] = log_e;
            self.band_sum[idx] += log_e;
            self.band_sq_sum[idx] += log_e * log_e;
            if let Some(prev) = self.prev_band {
                self.band_delta_sum[idx] += (log_e - prev[idx]).abs();
            }
            weighted_freq += freq_hz * energy;
            total_energy += energy;
        }
        self.prev_band = Some(bands);

        let rms = frame_power.sqrt();
        let zcr = zero_crossing_rate(samples);
        let centroid = if total_energy > 1e-12 {
            (weighted_freq / total_energy) / 8000.0
        } else {
            0.0
        };
        let peak = samples.iter().fold(0.0_f64, |acc, &v| acc.max(v.abs()));
        let crest = if rms > 1e-9 { peak / rms } else { 0.0 };

        // Populate 16 global prosodic/spectral ratios across frame sub-windows.
        self.extra_sum[0] += (rms + 1e-9).ln();
        self.extra_sum[1] += zcr;
        self.extra_sum[2] += centroid;
        self.extra_sum[3] += crest;
        for q in 0..4 {
            let start = q * (samples.len() / 4);
            let end = ((q + 1) * (samples.len() / 4)).min(samples.len());
            let sub_rms = mean_square(&samples[start..end]).sqrt();
            self.extra_sum[4 + q] += (sub_rms + 1e-9).ln();
            self.extra_sum[8 + q] += zero_crossing_rate(&samples[start..end]);
            let band_lo = bands[q * 4] + bands[q * 4 + 1];
            let band_hi = bands[q * 4 + 2] + bands[q * 4 + 3];
            self.extra_sum[12 + q] += band_hi - band_lo;
        }
    }

    fn build_embedding(&self) -> Vec<f32> {
        let n = f64::from(self.voiceprint_eligible_frames.max(1));
        let mut raw = [0.0_f64; EMBEDDING_DIM];
        for i in 0..16 {
            let mean = self.band_sum[i] / n;
            let var = (self.band_sq_sum[i] / n - mean * mean).max(0.0);
            raw[i] = mean;
            raw[16 + i] = var.sqrt();
            raw[32 + i] = self.band_delta_sum[i] / n;
            raw[48 + i] = self.extra_sum[i] / n;
        }
        let norm = raw.iter().map(|v| v * v).sum::<f64>().sqrt();
        let scale = if norm > 1e-12 { 1.0 / norm } else { 1.0 };
        raw.iter().map(|&v| (v * scale) as f32).collect()
    }

    fn compute_snr_db(&self) -> f64 {
        let signal_power = if self.voiced_frames > 0 {
            self.voiced_power_sum / f64::from(self.voiced_frames)
        } else {
            1e-12
        };
        let noise_power = if self.noise_frames > 0 {
            (self.noise_power_sum / f64::from(self.noise_frames)).max(1e-12)
        } else {
            // Standard 16-bit PCM noise floor when no silence frames were observed.
            1e-9
        };
        let ratio = (signal_power / noise_power).max(1e-12);
        (10.0 * ratio.log10()).clamp(-20.0, 96.0)
    }
}

/// Local SQLite store for voiceprint enrollment sample metadata (no raw audio).
pub struct LocalSampleStore {
    conn: Connection,
}

impl LocalSampleStore {
    pub fn open(storage_root: &Path) -> Result<Self, SoundTitleError> {
        std::fs::create_dir_all(storage_root)
            .map_err(|_| storage_error("cannot create sample dir"))?;
        let db_path = storage_root.join("soundtitle_samples.sqlite3");
        let conn = Connection::open(db_path).map_err(|_| storage_error("cannot open sample db"))?;
        conn.execute_batch(
            "CREATE TABLE IF NOT EXISTS soundtitle_voice_samples_local (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                session_id TEXT NOT NULL,
                embedding_json TEXT NOT NULL,
                embedding_version TEXT NOT NULL,
                duration_s REAL NOT NULL,
                voiced_s REAL NOT NULL,
                snr_db REAL NOT NULL,
                source TEXT NOT NULL,
                prompt_id TEXT NOT NULL,
                original_sample_rate_hz INTEGER NOT NULL,
                quantization_bits INTEGER NOT NULL,
                vad_result_json TEXT NOT NULL,
                captured_at_ms INTEGER NOT NULL
            );",
        )
        .map_err(|_| storage_error("cannot initialize sample schema"))?;
        Ok(Self { conn })
    }

    pub fn insert(
        &self,
        session_id: &str,
        sample: &VoiceSampleRecord,
    ) -> Result<i64, SoundTitleError> {
        let embedding_json = serde_json::to_string(&sample.embedding)
            .map_err(|_| storage_error("cannot serialize embedding"))?;
        let vad_json = serde_json::to_string(&sample.vad_result)
            .map_err(|_| storage_error("cannot serialize vad_result"))?;
        self.conn
            .execute(
                "INSERT INTO soundtitle_voice_samples_local (
                    session_id, embedding_json, embedding_version, duration_s, voiced_s, snr_db,
                    source, prompt_id, original_sample_rate_hz, quantization_bits, vad_result_json,
                    captured_at_ms
                ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)",
                params![
                    session_id,
                    embedding_json,
                    sample.embedding_version,
                    sample.duration_s,
                    sample.voiced_s,
                    sample.snr_db,
                    sample.source,
                    sample.prompt_id,
                    sample.original_sample_rate_hz,
                    sample.quantization_bits,
                    vad_json,
                    sample.captured_at_ms,
                ],
            )
            .map_err(|_| storage_error("cannot insert voice sample"))?;
        Ok(self.conn.last_insert_rowid())
    }

    pub fn list(&self) -> Result<Vec<VoiceSampleRecord>, SoundTitleError> {
        let mut stmt = self
            .conn
            .prepare(
                "SELECT embedding_json, embedding_version, duration_s, voiced_s, snr_db,
                        source, prompt_id, original_sample_rate_hz, quantization_bits,
                        vad_result_json, captured_at_ms
                 FROM soundtitle_voice_samples_local
                 ORDER BY id ASC",
            )
            .map_err(|_| storage_error("cannot prepare sample query"))?;
        let rows = stmt
            .query_map([], |row| {
                let emb_str: String = row.get(0)?;
                let vad_str: String = row.get(9)?;
                Ok((
                    emb_str,
                    row.get::<_, String>(1)?,
                    row.get::<_, f64>(2)?,
                    row.get::<_, f64>(3)?,
                    row.get::<_, f64>(4)?,
                    row.get::<_, String>(5)?,
                    row.get::<_, String>(6)?,
                    row.get::<_, u32>(7)?,
                    row.get::<_, u16>(8)?,
                    vad_str,
                    row.get::<_, i64>(10)?,
                ))
            })
            .map_err(|_| storage_error("cannot query voice samples"))?;

        let mut out = Vec::new();
        for row in rows {
            let (
                emb_str,
                embedding_version,
                duration_s,
                voiced_s,
                snr_db,
                source,
                prompt_id,
                original_sample_rate_hz,
                quantization_bits,
                vad_str,
                captured_at_ms,
            ) = row.map_err(|_| storage_error("cannot read voice sample row"))?;
            let embedding: Vec<f32> = serde_json::from_str(&emb_str)
                .map_err(|_| storage_error("corrupt embedding_json"))?;
            let vad_result: VadSummary = serde_json::from_str(&vad_str)
                .map_err(|_| storage_error("corrupt vad_result_json"))?;
            out.push(VoiceSampleRecord {
                embedding,
                embedding_version,
                duration_s,
                voiced_s,
                snr_db,
                source,
                prompt_id,
                original_sample_rate_hz,
                quantization_bits,
                vad_result,
                captured_at_ms,
            });
        }
        Ok(out)
    }
}

fn decode_pcm16le(b64: &str) -> Result<Zeroizing<Vec<f64>>, SoundTitleError> {
    let raw = Zeroizing::new(
        STANDARD
            .decode(b64)
            .map_err(|_| invalid_capture("invalid base64 pcm frame"))?,
    );
    if raw.len() != 960 {
        return Err(invalid_capture("pcm frame must be 960 bytes"));
    }
    let mut out = Zeroizing::new(Vec::with_capacity(480));
    for &chunk in raw.as_chunks::<2>().0 {
        let sample = i16::from_le_bytes(chunk);
        out.push(f64::from(sample) / 32768.0);
    }
    Ok(out)
}

fn mean_square(samples: &[f64]) -> f64 {
    if samples.is_empty() {
        return 0.0;
    }
    let sum: f64 = samples.iter().map(|&x| x * x).sum();
    sum / (samples.len() as f64)
}

fn zero_crossing_rate(samples: &[f64]) -> f64 {
    if samples.len() < 2 {
        return 0.0;
    }
    let mut crossings = 0_usize;
    for pair in samples.windows(2) {
        if (pair[0] >= 0.0) != (pair[1] >= 0.0) {
            crossings += 1;
        }
    }
    (crossings as f64) / ((samples.len() - 1) as f64)
}

fn goertzel_energy(samples: &[f64], target_hz: f64, sample_rate_hz: f64) -> f64 {
    let n = samples.len() as f64;
    if n <= 0.0 {
        return 0.0;
    }
    let k = (0.5 + (n * target_hz) / sample_rate_hz).floor();
    let omega = (2.0 * PI * k) / n;
    let coeff = 2.0 * omega.cos();
    let mut q0;
    let mut q1 = 0.0_f64;
    let mut q2 = 0.0_f64;
    for &sample in samples {
        q0 = coeff * q1 - q2 + sample;
        q2 = q1;
        q1 = q0;
    }
    let power = q1 * q1 + q2 * q2 - coeff * q1 * q2;
    (power / (n * n)).max(0.0)
}

fn encode_f32_le(values: &[f32]) -> Vec<u8> {
    let mut bytes = Vec::with_capacity(values.len() * 4);
    for &v in values {
        bytes.extend_from_slice(&v.to_le_bytes());
    }
    bytes
}

fn sha256_hex(bytes: &[u8]) -> String {
    let digest = Sha256::digest(bytes);
    let mut out = String::with_capacity(64);
    for b in digest {
        use std::fmt::Write as _;
        let _ = write!(&mut out, "{b:02x}");
    }
    out
}

fn generate_session_id() -> Result<String, SoundTitleError> {
    let mut buf = [0u8; 16];
    OsRng.fill_bytes(&mut buf);
    let mut id = String::with_capacity(36);
    id.push_str("cap-");
    for b in buf {
        use std::fmt::Write as _;
        let _ = write!(&mut id, "{b:02x}");
    }
    Ok(id)
}

fn invalid_capture(message: &str) -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::InvalidInput,
        message: message.to_owned(),
        retryable: false,
    }
}

fn storage_error(message: &str) -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::StorageFailure,
        message: message.to_owned(),
        retryable: false,
    }
}
