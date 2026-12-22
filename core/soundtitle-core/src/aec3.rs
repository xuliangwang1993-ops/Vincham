//! WebRTC AEC3 processing adapter.
//!
//! This module only adapts the mature WebRTC AudioProcessing AEC3 implementation to the
//! SoundTitle fixed frame format. It is not voiceprint authentication and does not prove that
//! physical echo cancellation succeeded.

use std::sync::{Mutex, MutexGuard};

use webrtc_audio_processing::config::{EchoCanceller, HighPassFilter};
use webrtc_audio_processing::{Config, Processor};
use zeroize::Zeroizing;

use crate::error::{SoundTitleError, SoundTitleErrorCode};

pub const SAMPLE_RATE_HZ: u32 = 48_000;
pub const FRAME_DURATION_MS: u32 = 10;
pub const SAMPLES_PER_FRAME: usize = 480;

/// Signal statistics reported by the AEC3 processor.
///
/// These are processing diagnostics, not authentication signals or a pass rate.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Aec3Stats {
    pub render_frames: u64,
    pub capture_frames: u64,
    pub echo_return_loss: Option<f64>,
    pub echo_return_loss_enhancement: Option<f64>,
    pub residual_echo_likelihood: Option<f64>,
    pub residual_echo_likelihood_recent_max: Option<f64>,
    pub delay_ms: Option<u32>,
}

struct Aec3State {
    processor: Processor,
    render_frames: u64,
    capture_frames: u64,
}

/// Serialized wrapper around the WebRTC AEC3 [`Processor`].
///
/// The wrapper accepts exactly 480 mono `f32` samples (48 kHz, 10 ms). Render reference frames
/// update AEC3's render history whenever playback audio is available (callers may feed zero
/// frames for playback silence). Capture frames are always processed as valid 10 ms frames; they
/// are not gated on a fresh render frame so continuous audio and the acoustic tail keep flowing.
/// All processor access is serialized by a mutex.
pub struct Aec3Processor {
    state: Mutex<Aec3State>,
}

impl Aec3Processor {
    pub fn new() -> Result<Self, SoundTitleError> {
        let processor = Processor::new(SAMPLE_RATE_HZ).map_err(|_| initialization_failed())?;
        processor.set_config(Config {
            echo_canceller: Some(EchoCanceller::Full {
                stream_delay_ms: None,
            }),
            high_pass_filter: Some(HighPassFilter::default()),
            ..Config::default()
        });
        Ok(Self {
            state: Mutex::new(Aec3State {
                processor,
                render_frames: 0,
                capture_frames: 0,
            }),
        })
    }

    /// Feeds one render reference frame into AEC3 through the documented playback reference
    /// path.
    ///
    /// Uses `process_render_frame` on a private zeroizing copy; the processed render output is
    /// discarded because SoundTitle only supplies AEC3's reference history and never replaces the
    /// caller's playback audio.
    pub fn process_render_reference(&self, render: &[f32]) -> Result<(), SoundTitleError> {
        let mut frame = validate_and_copy(render)?;
        let mut state = self.lock_state()?;
        state
            .processor
            .process_render_frame(std::iter::once(frame.as_mut_slice()))
            .map_err(|_| processing_failed())?;
        state.render_frames = state.render_frames.saturating_add(1);
        Ok(())
    }

    /// Processes one capture frame with WebRTC AEC3.
    ///
    /// Every valid 480-sample frame is processed regardless of whether a render frame arrived
    /// recently. The returned buffer is zeroized on drop. The input slice is copied into a
    /// zeroizing buffer before processing.
    pub fn process_capture_frame(
        &self,
        capture: &[f32],
    ) -> Result<Zeroizing<Vec<f32>>, SoundTitleError> {
        let mut frame = validate_and_copy(capture)?;
        let mut state = self.lock_state()?;
        state
            .processor
            .process_capture_frame(std::iter::once(frame.as_mut_slice()))
            .map_err(|_| processing_failed())?;
        state.capture_frames = state.capture_frames.saturating_add(1);
        Ok(frame)
    }

    /// Returns processing statistics and frame counters.
    pub fn stats(&self) -> Result<Aec3Stats, SoundTitleError> {
        let state = self.lock_state()?;
        let raw = state.processor.get_stats();
        Ok(Aec3Stats {
            render_frames: state.render_frames,
            capture_frames: state.capture_frames,
            echo_return_loss: raw.echo_return_loss,
            echo_return_loss_enhancement: raw.echo_return_loss_enhancement,
            residual_echo_likelihood: raw.residual_echo_likelihood,
            residual_echo_likelihood_recent_max: raw.residual_echo_likelihood_recent_max,
            delay_ms: raw.delay_ms,
        })
    }

    fn lock_state(&self) -> Result<MutexGuard<'_, Aec3State>, SoundTitleError> {
        self.state.lock().map_err(|_| state_unavailable())
    }
}

fn validate_and_copy(samples: &[f32]) -> Result<Zeroizing<Vec<f32>>, SoundTitleError> {
    if samples.len() != SAMPLES_PER_FRAME {
        return Err(invalid_input("aec3 frame must contain exactly 480 samples"));
    }
    if samples.iter().any(|sample| !sample.is_finite()) {
        return Err(invalid_input("aec3 frame samples must be finite"));
    }
    Ok(Zeroizing::new(samples.to_vec()))
}

fn invalid_input(message: &str) -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::InvalidInput,
        message: message.to_owned(),
        retryable: false,
    }
}

fn initialization_failed() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::Internal,
        message: "aec3 processor initialization failed".to_owned(),
        retryable: false,
    }
}

fn processing_failed() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::Internal,
        message: "aec3 processing failed".to_owned(),
        retryable: false,
    }
}

fn state_unavailable() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::Internal,
        message: "aec3 processor state unavailable".to_owned(),
        retryable: false,
    }
}
