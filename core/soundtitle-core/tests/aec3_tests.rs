use std::sync::{Arc, Barrier};
use std::thread;

use soundtitle_core::aec3::{Aec3Processor, SAMPLES_PER_FRAME};
use soundtitle_core::error::{SoundTitleError, SoundTitleErrorCode};

const SAMPLE_RATE_HZ: f32 = 48_000.0;

fn test_failure() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::Internal,
        message: "test assertion failed".to_owned(),
        retryable: false,
    }
}

fn sine_frame(frequency_hz: f32, amplitude: f32, phase: f32) -> Vec<f32> {
    (0..SAMPLES_PER_FRAME)
        .map(|index| {
            let time = index as f32 / SAMPLE_RATE_HZ;
            (2.0 * std::f32::consts::PI * frequency_hz * time + phase).sin() * amplitude
        })
        .collect()
}

fn assert_invalid<T>(result: Result<T, SoundTitleError>) -> Result<(), SoundTitleError> {
    match result {
        Err(error) => {
            assert_eq!(error.code, SoundTitleErrorCode::InvalidInput);
            assert!(!error.retryable);
            Ok(())
        }
        Ok(_) => Err(test_failure()),
    }
}

#[test]
fn constructs_processor_with_empty_stats() -> Result<(), SoundTitleError> {
    fn assert_send_sync<T: Send + Sync>() {}

    assert_send_sync::<Aec3Processor>();
    let processor = Aec3Processor::new()?;
    let stats = processor.stats()?;
    assert_eq!(stats.render_frames, 0);
    assert_eq!(stats.capture_frames, 0);
    Ok(())
}

#[test]
fn rejects_wrong_frame_lengths() -> Result<(), SoundTitleError> {
    let processor = Aec3Processor::new()?;
    for length in [0_usize, 1, 479, 481, 960] {
        let samples = vec![0.1_f32; length];
        assert_invalid(processor.process_render_reference(&samples))?;
        assert_invalid(processor.process_capture_frame(&samples))?;
    }
    let stats = processor.stats()?;
    assert_eq!(stats.render_frames, 0);
    assert_eq!(stats.capture_frames, 0);
    Ok(())
}

#[test]
fn rejects_non_finite_samples() -> Result<(), SoundTitleError> {
    let processor = Aec3Processor::new()?;
    for value in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY] {
        for index in [0_usize, 239, 479] {
            let mut render = vec![0.1_f32; SAMPLES_PER_FRAME];
            render[index] = value;
            assert_invalid(processor.process_render_reference(&render))?;

            let mut capture = vec![0.1_f32; SAMPLES_PER_FRAME];
            capture[index] = value;
            assert_invalid(processor.process_capture_frame(&capture))?;
        }
    }
    Ok(())
}

#[test]
fn capture_runs_without_render_and_continues_after_render_stops() -> Result<(), SoundTitleError> {
    let processor = Aec3Processor::new()?;
    let render = sine_frame(440.0, 0.3, 0.0);
    let capture = sine_frame(220.0, 0.2, 0.0);

    let first = processor.process_capture_frame(&capture)?;
    assert_eq!(first.len(), SAMPLES_PER_FRAME);
    assert!(first.iter().all(|sample| sample.is_finite()));

    for _ in 0..3 {
        processor.process_render_reference(&render)?;
    }

    for _ in 0..5 {
        let processed = processor.process_capture_frame(&capture)?;
        assert_eq!(processed.len(), SAMPLES_PER_FRAME);
        assert!(processed.iter().all(|sample| sample.is_finite()));
    }

    let stats = processor.stats()?;
    assert_eq!(stats.render_frames, 3);
    assert_eq!(stats.capture_frames, 6);
    Ok(())
}

#[test]
fn render_frames_accumulate_without_capture() -> Result<(), SoundTitleError> {
    let processor = Aec3Processor::new()?;
    let render = sine_frame(440.0, 0.3, 0.0);
    let silence = vec![0.0_f32; SAMPLES_PER_FRAME];

    for _ in 0..4 {
        processor.process_render_reference(&render)?;
    }
    processor.process_render_reference(&silence)?;

    let stats = processor.stats()?;
    assert_eq!(stats.render_frames, 5);
    assert_eq!(stats.capture_frames, 0);
    Ok(())
}

#[test]
fn concurrent_calls_are_serialized_and_preserve_order() -> Result<(), SoundTitleError> {
    let processor = Arc::new(Aec3Processor::new()?);
    let render = Arc::new(sine_frame(440.0, 0.3, 0.0));

    let render_barrier = Arc::new(Barrier::new(8));
    let mut render_handles = Vec::new();
    for _ in 0..8 {
        let processor = Arc::clone(&processor);
        let render = Arc::clone(&render);
        let barrier = Arc::clone(&render_barrier);
        render_handles.push(thread::spawn(move || {
            barrier.wait();
            processor.process_render_reference(render.as_slice())
        }));
    }
    for handle in render_handles {
        match handle.join() {
            Ok(Ok(())) => {}
            Ok(Err(_)) => return Err(test_failure()),
            Err(_) => return Err(test_failure()),
        }
    }

    let after_render = processor.stats()?;
    assert_eq!(after_render.render_frames, 8);
    assert_eq!(after_render.capture_frames, 0);

    let capture = Arc::new(sine_frame(220.0, 0.2, 0.0));
    let capture_barrier = Arc::new(Barrier::new(8));
    let mut capture_handles = Vec::new();
    for _ in 0..8 {
        let processor = Arc::clone(&processor);
        let capture = Arc::clone(&capture);
        let barrier = Arc::clone(&capture_barrier);
        capture_handles.push(thread::spawn(move || {
            barrier.wait();
            processor.process_capture_frame(capture.as_slice())
        }));
    }

    let mut capture_successes = 0_usize;
    for handle in capture_handles {
        match handle.join() {
            Ok(Ok(frame)) => {
                assert_eq!(frame.len(), SAMPLES_PER_FRAME);
                assert!(frame.iter().all(|sample| sample.is_finite()));
                capture_successes += 1;
            }
            Ok(Err(_)) => return Err(test_failure()),
            Err(_) => return Err(test_failure()),
        }
    }
    assert_eq!(capture_successes, 8);

    let after_capture = processor.stats()?;
    assert_eq!(after_capture.render_frames, 8);
    assert_eq!(after_capture.capture_frames, 8);
    Ok(())
}

#[test]
fn errors_and_stats_do_not_expose_raw_audio() -> Result<(), SoundTitleError> {
    let processor = Aec3Processor::new()?;

    let distinctive_samples = vec![1234.5_f32; SAMPLES_PER_FRAME - 1];
    match processor.process_render_reference(&distinctive_samples) {
        Err(error) => {
            assert_eq!(error.code, SoundTitleErrorCode::InvalidInput);
            assert!(!format!("{:?}", error).contains("1234.5"));
            assert!(!error.message.contains("1234.5"));
        }
        Ok(_) => return Err(test_failure()),
    }

    let mut non_finite = vec![0.25_f32; SAMPLES_PER_FRAME];
    non_finite[123] = f32::NAN;
    match processor.process_capture_frame(&non_finite) {
        Err(error) => {
            assert_eq!(error.code, SoundTitleErrorCode::InvalidInput);
            assert!(!format!("{:?}", error).contains("NaN"));
            assert!(!error.message.contains("NaN"));
        }
        Ok(_) => return Err(test_failure()),
    }

    let stats = processor.stats()?;
    let stats_debug = format!("{:?}", stats);
    assert!(!stats_debug.contains("1234.5"));
    assert!(!stats_debug.contains("0.25"));
    Ok(())
}

#[test]
fn synthetic_render_capture_smoke_reports_non_authentication_stats() -> Result<(), SoundTitleError>
{
    let processor = Aec3Processor::new()?;
    let render = sine_frame(440.0, 0.3, 0.0);
    let mut capture = sine_frame(220.0, 0.2, 0.0);
    for (capture_sample, render_sample) in capture.iter_mut().zip(render.iter()) {
        *capture_sample += render_sample * 0.2;
    }

    processor.process_render_reference(&render)?;
    let processed = processor.process_capture_frame(&capture)?;
    assert_eq!(processed.len(), SAMPLES_PER_FRAME);
    assert!(processed.iter().all(|sample| sample.is_finite()));

    let stats = processor.stats()?;
    assert_eq!(stats.render_frames, 1);
    assert_eq!(stats.capture_frames, 1);
    println!("aec3 synthetic smoke stats (not authentication): {stats:?}");
    Ok(())
}
