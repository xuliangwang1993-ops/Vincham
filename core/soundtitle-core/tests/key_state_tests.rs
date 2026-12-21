use soundtitle_core::error::{SoundTitleError, SoundTitleErrorCode};
use soundtitle_core::key_state::{EnrollmentRound, KeyColor, KeyState, KeyStateMachine, KeyStatus};

const PHRASE_ID: &str = "enrollment-phrase-primary";

fn test_failure() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::Internal,
        message: "test assertion failed".to_owned(),
        retryable: false,
    }
}

fn valid_round(template: &EnrollmentRound, round: u8) -> EnrollmentRound {
    EnrollmentRound {
        round,
        phrase_id: template.phrase_id.clone(),
        semantic_verified: true,
        voice_verified: true,
        echo_clean: true,
        completed_at_ms: i64::from(round) * 1_000,
    }
}

fn started_machine() -> Result<(KeyStateMachine, EnrollmentRound), SoundTitleError> {
    let mut machine = KeyStateMachine::new();
    let template = machine.start_enrollment(PHRASE_ID)?;
    Ok((machine, template))
}

fn expect_error(
    result: Result<KeyStatus, SoundTitleError>,
    code: SoundTitleErrorCode,
) -> Result<(), SoundTitleError> {
    match result {
        Err(error) => {
            assert_eq!(error.code, code);
            Ok(())
        }
        Ok(_) => Err(test_failure()),
    }
}

fn expect_start_error(
    result: Result<EnrollmentRound, SoundTitleError>,
    code: SoundTitleErrorCode,
) -> Result<(), SoundTitleError> {
    match result {
        Err(error) => {
            assert_eq!(error.code, code);
            Ok(())
        }
        Ok(_) => Err(test_failure()),
    }
}

#[test]
fn unregistered_key_requires_day_one_activation() -> Result<(), SoundTitleError> {
    let mut machine = KeyStateMachine::new();
    let initial = machine.status();
    assert_eq!(initial.state, KeyState::Unregistered);
    assert_eq!(initial.color, KeyColor::Red);
    assert_eq!(initial.enrollment_round, 0);
    assert_eq!(initial.required_rounds, 5);
    assert!(!initial.can_gate_agent);
    assert!(!initial.can_passive_enroll);
    assert!(!machine.can_gate_agent());
    assert!(!machine.is_green_active());

    let active = machine.activate_day_one()?;
    assert_eq!(active.state, KeyState::RedDayOne);
    assert_eq!(active.color, KeyColor::Red);
    assert!(active.can_gate_agent);
    assert!(!active.can_passive_enroll);
    assert!(machine.can_gate_agent());
    assert!(!machine.is_green_active());

    let _ = machine.activate_day_one()?;
    assert_eq!(machine.status().state, KeyState::RedDayOne);
    Ok(())
}

#[test]
fn start_enrollment_activates_red_day_one_and_returns_first_round_template(
) -> Result<(), SoundTitleError> {
    let (machine, template) = started_machine()?;
    let status = machine.status();
    assert_eq!(status.state, KeyState::RedDayOne);
    assert_eq!(status.color, KeyColor::Red);
    assert!(status.can_gate_agent);
    assert_eq!(template.round, 1);
    assert_eq!(template.phrase_id, PHRASE_ID);
    assert!(!template.semantic_verified);
    assert!(!template.voice_verified);
    assert!(!template.echo_clean);
    Ok(())
}

#[test]
fn exactly_five_complete_rounds_upgrade_to_green() -> Result<(), SoundTitleError> {
    let (mut machine, template) = started_machine()?;

    for round_number in 1..=5 {
        let round = valid_round(&template, round_number);
        let status = machine.submit_enrollment_round(&round)?;
        assert_eq!(status.enrollment_round, round_number);
        assert_eq!(status.required_rounds, 5);
        assert!(status.can_gate_agent);
        if round_number < 5 {
            assert_eq!(status.state, KeyState::RedDayOne);
            assert_eq!(status.color, KeyColor::Red);
            assert!(!status.can_passive_enroll);
            assert!(!machine.is_green_active());
        } else {
            assert_eq!(status.state, KeyState::GreenActive);
            assert_eq!(status.color, KeyColor::Green);
            assert!(status.can_passive_enroll);
            assert!(machine.is_green_active());
        }
    }

    let final_status = machine.status();
    assert_eq!(final_status.enrollment_round, 5);
    assert_eq!(final_status.state, KeyState::GreenActive);
    expect_start_error(
        machine.start_enrollment(PHRASE_ID),
        SoundTitleErrorCode::InvalidInput,
    )?;
    let repeat = valid_round(&template, 5);
    expect_error(
        machine.submit_enrollment_round(&repeat),
        SoundTitleErrorCode::InvalidInput,
    )?;
    Ok(())
}

#[test]
fn missing_verification_item_does_not_count_the_round() -> Result<(), SoundTitleError> {
    let (mut machine, template) = started_machine()?;

    let mut missing_semantic = valid_round(&template, 1);
    missing_semantic.semantic_verified = false;
    expect_error(
        machine.submit_enrollment_round(&missing_semantic),
        SoundTitleErrorCode::SemanticPasswordRejected,
    )?;
    assert_eq!(machine.status().enrollment_round, 0);
    assert_eq!(machine.status().state, KeyState::RedDayOne);

    let mut missing_voice = valid_round(&template, 1);
    missing_voice.voice_verified = false;
    expect_error(
        machine.submit_enrollment_round(&missing_voice),
        SoundTitleErrorCode::VoiceRejected,
    )?;
    assert_eq!(machine.status().enrollment_round, 0);

    let mut missing_echo = valid_round(&template, 1);
    missing_echo.echo_clean = false;
    expect_error(
        machine.submit_enrollment_round(&missing_echo),
        SoundTitleErrorCode::EchoContamination,
    )?;
    assert_eq!(machine.status().enrollment_round, 0);

    let complete = valid_round(&template, 1);
    let status = machine.submit_enrollment_round(&complete)?;
    assert_eq!(status.enrollment_round, 1);
    Ok(())
}

#[test]
fn skipped_and_duplicate_rounds_are_rejected() -> Result<(), SoundTitleError> {
    let (mut machine, template) = started_machine()?;

    let skipped = valid_round(&template, 2);
    expect_error(
        machine.submit_enrollment_round(&skipped),
        SoundTitleErrorCode::InvalidInput,
    )?;
    assert_eq!(machine.status().enrollment_round, 0);

    let first = valid_round(&template, 1);
    let status = machine.submit_enrollment_round(&first)?;
    assert_eq!(status.enrollment_round, 1);

    let duplicate = valid_round(&template, 1);
    expect_error(
        machine.submit_enrollment_round(&duplicate),
        SoundTitleErrorCode::InvalidInput,
    )?;
    assert_eq!(machine.status().enrollment_round, 1);

    let skipped_three = valid_round(&template, 3);
    expect_error(
        machine.submit_enrollment_round(&skipped_three),
        SoundTitleErrorCode::InvalidInput,
    )?;
    assert_eq!(machine.status().enrollment_round, 1);

    let second = valid_round(&template, 2);
    let status = machine.submit_enrollment_round(&second)?;
    assert_eq!(status.enrollment_round, 2);
    Ok(())
}

#[test]
fn invalid_enrollment_inputs_and_inactive_states_are_rejected() -> Result<(), SoundTitleError> {
    let mut machine = KeyStateMachine::new();
    expect_start_error(
        machine.start_enrollment("   "),
        SoundTitleErrorCode::InvalidInput,
    )?;
    assert_eq!(machine.status().state, KeyState::Unregistered);

    let (mut machine, template) = started_machine()?;
    let mut wrong_phrase = valid_round(&template, 1);
    wrong_phrase.phrase_id = "different-phrase".to_owned();
    expect_error(
        machine.submit_enrollment_round(&wrong_phrase),
        SoundTitleErrorCode::InvalidInput,
    )?;

    let mut negative_time = valid_round(&template, 1);
    negative_time.completed_at_ms = -1;
    expect_error(
        machine.submit_enrollment_round(&negative_time),
        SoundTitleErrorCode::InvalidInput,
    )?;
    assert_eq!(machine.status().enrollment_round, 0);

    let suspended = machine.suspend()?;
    assert_eq!(suspended.state, KeyState::Suspended);
    assert!(!suspended.can_gate_agent);
    assert!(!suspended.can_passive_enroll);
    expect_error(
        machine.submit_enrollment_round(&valid_round(&template, 1)),
        SoundTitleErrorCode::PermissionDenied,
    )?;
    expect_start_error(
        machine.start_enrollment(PHRASE_ID),
        SoundTitleErrorCode::PermissionDenied,
    )?;

    let revoked = machine.revoke()?;
    assert_eq!(revoked.state, KeyState::Revoked);
    assert!(!revoked.can_gate_agent);
    match machine.revoke() {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::PermissionDenied),
        Ok(_) => return Err(test_failure()),
    }
    Ok(())
}
