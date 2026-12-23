//! Audio capture and echo-cancellation module for the SoundTitle core.
//!
//! The WebRTC AEC3 processing adapter is exposed through [`crate::aec3`]. It is a processing
//! adapter, not voiceprint authentication.

#[cfg(feature = "aec3")]
pub use crate::aec3::{Aec3Processor, Aec3Stats};
