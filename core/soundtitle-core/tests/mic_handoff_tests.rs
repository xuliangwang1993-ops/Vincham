use soundtitle_core::error::SoundTitleErrorCode;
use soundtitle_core::mic_handoff::{resolve_mic_return, MicHandoff, MicHandoffState, VoiceCommand};

#[test]
fn full_handoff_cycle_returns_mic_to_the_giver() {
    let mut h = MicHandoff::new();
    assert_eq!(h.state(), &MicHandoffState::Idle);
    h.request("agent-1", true).unwrap();
    assert_eq!(h.owner(), Some("agent-1"));
    h.begin_listening().unwrap();
    let owner = h.finish().unwrap();
    assert_eq!(owner, "agent-1");
    h.acknowledge_return().unwrap();
    assert_eq!(h.state(), &MicHandoffState::Idle);
}

#[test]
fn request_requires_mic_handoff_promise_and_agent_id() {
    let mut h = MicHandoff::new();
    assert_eq!(
        h.request("agent-1", false).unwrap_err().code,
        SoundTitleErrorCode::InvalidInput
    );
    assert_eq!(
        h.request("", true).unwrap_err().code,
        SoundTitleErrorCode::InvalidInput
    );
    assert_eq!(h.state(), &MicHandoffState::Idle);
}

#[test]
fn second_request_while_in_progress_is_denied() {
    let mut h = MicHandoff::new();
    h.request("agent-1", true).unwrap();
    assert_eq!(
        h.request("agent-2", true).unwrap_err().code,
        SoundTitleErrorCode::PermissionDenied
    );
}

#[test]
fn listening_requires_a_request_and_finish_requires_listening() {
    let mut h = MicHandoff::new();
    assert_eq!(
        h.begin_listening().unwrap_err().code,
        SoundTitleErrorCode::InvalidInput
    );
    h.request("agent-1", true).unwrap();
    assert_eq!(
        h.finish().unwrap_err().code,
        SoundTitleErrorCode::InvalidInput
    );
}

#[test]
fn cancel_returns_the_owner_and_resets() {
    let mut h = MicHandoff::new();
    h.request("agent-1", true).unwrap();
    h.begin_listening().unwrap();
    assert_eq!(h.cancel(), Some("agent-1".to_owned()));
    assert_eq!(h.state(), &MicHandoffState::Idle);
    assert_eq!(h.cancel(), None);
}

#[test]
fn single_agent_always_gets_the_mic_back() {
    let agents = vec!["agent-1".to_owned()];
    assert_eq!(
        resolve_mic_return("agent-1", &agents, Some("someone-else")),
        Some("agent-1".to_owned())
    );
    assert_eq!(
        resolve_mic_return("agent-1", &[], None),
        Some("agent-1".to_owned())
    );
}

#[test]
fn several_agents_use_voice_pick_or_default_to_the_giver() {
    let agents = vec!["agent-1".to_owned(), "agent-2".to_owned()];
    assert_eq!(
        resolve_mic_return("agent-1", &agents, None),
        Some("agent-1".to_owned())
    );
    assert_eq!(
        resolve_mic_return("agent-1", &agents, Some("agent-2")),
        Some("agent-2".to_owned())
    );
    assert_eq!(
        resolve_mic_return("agent-1", &agents, Some("unknown")),
        None
    );
}

#[test]
fn voice_command_round_trips() {
    assert_eq!(
        VoiceCommand::parse("raise_to_front"),
        Some(VoiceCommand::RaiseToFront)
    );
    assert_eq!(
        VoiceCommand::parse("handoff_to_background"),
        Some(VoiceCommand::HandoffToBackground)
    );
    assert_eq!(VoiceCommand::parse("nope"), None);
    assert_eq!(VoiceCommand::RaiseToFront.as_str(), "raise_to_front");
}
