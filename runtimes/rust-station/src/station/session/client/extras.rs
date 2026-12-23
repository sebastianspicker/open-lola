//! Initiator control extras: bounce-back, a chat and the test signal.

use super::super::client_cleanup::ClientDisconnectGuard;
use super::super::control::{build_session_control, send_control_datagram_or_drop};
use super::super::types::session_cancelled;
use super::super::{SessionOptions, SessionResult};
use crate::config::StationSettings;
use crate::protocol::{MESG_CHAT, MESG_SEND_AUDIO_SIGNAL, MESG_SWITCH_ON_BB};
use crate::station::SessionError;
use std::thread;
use std::time::Duration;

/// The first step of an accepted session. The result records what was asked of
/// the peer, and only when it was sent.
pub(super) fn request_control_extras(
    settings: &StationSettings,
    options: &SessionOptions,
    result: &mut SessionResult,
    guard: &mut ClientDisconnectGuard<'_>,
) -> Result<(), SessionError> {
    if session_cancelled(options) {
        return Err(SessionError::PeerDisconnect(
            "session cancelled after media acquisition".into(),
        ));
    }
    if !options.control_extras {
        return Ok(());
    }
    for (kind, text) in [
        (MESG_SWITCH_ON_BB, ""),
        (MESG_CHAT, options.chat_text.as_str()),
        (MESG_SEND_AUDIO_SIGNAL, ""),
    ] {
        let message = build_session_control(
            settings,
            kind,
            &settings.network.local_ip,
            &settings.network.remote_ip,
            text,
            None,
        )
        .map_err(|error| SessionError::ControlHandshake(error.to_string()))?;
        if !send_control_datagram_or_drop(guard.socket, &message, guard.peer)? {
            continue;
        }
        result.messages_sent.push(format!("/{kind}"));
        match kind {
            MESG_SWITCH_ON_BB => {
                result.bounce_back = Some(true);
                guard.request_bounce_back();
            }
            MESG_CHAT => result.chat_messages.push(text.into()),
            _ => result.audio_signal_active = Some(true),
        }
    }
    thread::sleep(Duration::from_millis(20));
    Ok(())
}
