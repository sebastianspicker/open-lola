//! The one judgement of how a session ended, shared by initiator and listener.

use super::types::session_cancelled;
use super::{SessionOptions, SessionResult};
use crate::station::SessionError;

/// Whether `error` only reports that the operator's cancellation was observed.
pub(crate) fn is_cancellation(error: &SessionError) -> bool {
    matches!(error, SessionError::PeerDisconnect(reason) if reason.starts_with("session cancelled"))
}

/// Sets `ok`, `error` and `failure`. `stream` is how the session itself ended;
/// cleanup problems are not part of it, they stay in `cleanup_warnings`.
pub(super) fn finish_media_outcome(
    result: &mut SessionResult,
    options: &SessionOptions,
    stream: Result<(), SessionError>,
) {
    warn_about_lost_recording(result);
    if result.rejected {
        finish_rejection(result, options);
    } else if result.peer_disconnected() {
        if !enough_media(result, options) {
            result.ok = false;
            result.error = "peer disconnected before any media".into();
            result.failure = Some(SessionError::PeerDisconnect("before any media".into()));
        } else if options.persistent || options.duration_sec.is_some() {
            succeed(result);
        } else {
            // The peer may leave first, but it does not decide what was asked for.
            finish_finite(result, options);
        }
    } else if session_cancelled(options) && stream.as_ref().err().is_none_or(is_cancellation) {
        succeed(result);
    } else if let Err(error) = stream {
        result.ok = false;
        if result.error.is_empty() {
            result.error = error.to_string();
        }
        result.failure.get_or_insert(error);
    } else {
        finish_finite(result, options);
    }
}

fn succeed(result: &mut SessionResult) {
    result.ok = true;
    result.error.clear();
    result.failure = None;
}

/// A finite stream is good when every enabled direction reached its frame count.
fn finish_finite(result: &mut SessionResult, options: &SessionOptions) {
    let shortfall = media_shortfall(result, options);
    result.ok = result.error.is_empty() && shortfall.is_empty();
    if !result.ok && result.error.is_empty() {
        result.error = shortfall.join("; ");
        result.failure = Some(SessionError::Timeout(result.error.clone()));
    }
}

/// Whether there was any media: from the peer if this side receives, otherwise
/// its own.
fn enough_media(result: &SessionResult, options: &SessionOptions) -> bool {
    let video = !options.audio_only;
    if options.stream_rx_audio || (video && options.stream_rx_video) {
        return result.audio_frames_received + result.video_frames_received > 0;
    }
    let sends = options.stream_tx_audio || (video && options.stream_tx_video);
    !sends || result.audio_frames_sent + result.video_frames_sent > 0
}

/// The enabled directions that fell short of the requested frame count.
pub(super) fn media_shortfall(result: &SessionResult, options: &SessionOptions) -> Vec<String> {
    let expected = u64::from(options.stream_frames.max(1));
    let video = !options.audio_only;
    [
        (
            options.stream_tx_video && video,
            "local video",
            "sent",
            result.video_frames_sent,
        ),
        (
            options.stream_tx_audio,
            "local audio",
            "sent",
            result.audio_frames_sent,
        ),
        (
            options.stream_rx_video && video,
            "remote video",
            "received",
            result.video_frames_received,
        ),
        (
            options.stream_rx_audio,
            "remote audio",
            "received",
            result.audio_frames_received,
        ),
    ]
    .into_iter()
    .filter(|(enabled, _, _, frames)| *enabled && *frames < expected)
    .map(|(_, stream, verb, frames)| match frames {
        0 => format!("no {stream} {verb} (0 of {expected} frames)"),
        _ => format!("too little {stream} {verb} ({frames} of {expected} frames)"),
    })
    .collect()
}

fn finish_rejection(result: &mut SessionResult, options: &SessionOptions) {
    if !result.states.iter().any(|state| state == "REJECTED") {
        result.states.push("REJECTED".into());
    }
    if options.expected_rejection {
        result.ok = true;
    } else {
        let who = if options.peer_mode.eq_ignore_ascii_case("listen") {
            "rejected the peer's QUICKCONN"
        } else {
            "peer rejected QUICKCONN"
        };
        result.ok = false;
        result.error = if result.reject_text.is_empty() {
            who.into()
        } else {
            format!("{who}: {}", result.reject_text)
        };
        result.failure = Some(SessionError::ControlHandshake(result.error.clone()));
    }
    if result.states.last().map(String::as_str) != Some("IDLE") {
        result.states.push("IDLE".into());
    }
}

/// A failed recording does not fail the session, but it is never silent.
fn warn_about_lost_recording(result: &mut SessionResult) {
    let Some(recording) = &result.recording else {
        return;
    };
    if !(recording.counters.audio_failed || recording.counters.video_failed) {
        return;
    }
    let Some(error) = recording.first_error.as_deref() else {
        return;
    };
    if !result
        .cleanup_warnings
        .iter()
        .any(|warning| warning.contains(error))
    {
        result.cleanup_warnings.push(format!("recording: {error}"));
    }
}
