//! Responder refusals: why a QUICKCONN is rejected and how the peer is told.

use super::super::control::{build_session_control, send_control_datagram_or_drop};
use super::super::{SessionOptions, SessionResult};
use super::admission::{waits_on, Listener};
use super::handshake::{record_sent, video_negotiated};
use crate::config::StationSettings;
use crate::protocol::MESG_REJECT;
use crate::station::bounded::push_bounded;
use crate::station::sync::lock_unpoison;
use crate::station::SessionError;
use serde_json::Value;
use std::collections::BTreeMap;
use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// The local account of a refusal: the reason plus both values that differ.
pub(super) fn rejection_detail(
    reason: &str,
    settings: &StationSettings,
    options: &SessionOptions,
    capabilities: &BTreeMap<String, Value>,
) -> String {
    let asked = |key| capabilities.get(key).and_then(Value::as_i64).unwrap_or(0);
    let (bpp, bayer) =
        super::super::video::negotiated_output_format(settings, options, asked("COMP") == 1);
    let audio = "audio settings mismatch";
    let values: Vec<String> = [
        (audio, "SR", i64::from(settings.audio.sample_rate), "Hz"),
        (
            audio,
            "BPS",
            i64::from(settings.audio.bits_per_sample),
            "bit",
        ),
        (
            audio,
            "CHNLS",
            i64::from(settings.audio.channels),
            "channel(s)",
        ),
        (
            "video frame rate mismatch",
            "FPS",
            i64::from(settings.video.fps),
            "fps",
        ),
        ("video pixel format mismatch", "BPP", i64::from(bpp), "bpp"),
        (
            "video Bayer format mismatch",
            "BAYER",
            i64::from(bayer),
            "(Bayer)",
        ),
    ]
    .into_iter()
    .filter(|(of, key, ours, _)| *of == reason && asked(key) != *ours)
    .map(|(_, key, ours, unit)| {
        format!(
            "peer asked {} {unit}, this station uses {ours} {unit}",
            asked(key)
        )
    })
    .collect();
    if values.is_empty() {
        reason.into()
    } else {
        format!("{reason}: {}", values.join(", "))
    }
}

/// A persistent listener keeps the refusal in `reject_text` and waits for the
/// peer's next attempt, so it does not count as how the session ended.
pub(super) fn wait_on_after_rejection(shared: &Arc<Mutex<SessionResult>>) {
    let mut result = lock_unpoison(shared);
    // Without a refusal the reply did not get out, and that has been said.
    if !std::mem::take(&mut result.rejected) {
        return;
    }
    let detail: String = result
        .reject_text
        .chars()
        .map(|c| if c.is_control() { '?' } else { c })
        .collect();
    eprintln!("listen: rejected the peer's QUICKCONN: {detail}; still waiting");
}

pub(super) fn peer_rejection_reason(
    settings: &StationSettings,
    options: &SessionOptions,
    capabilities: &std::collections::BTreeMap<String, Value>,
) -> Option<&'static str> {
    if options.peer_reject {
        return Some("busy");
    }
    let audio_matches = capabilities.get("SR").and_then(Value::as_i64)
        == Some(i64::from(settings.audio.sample_rate))
        && capabilities.get("BPS").and_then(Value::as_i64)
            == Some(i64::from(settings.audio.bits_per_sample))
        && capabilities.get("CHNLS").and_then(Value::as_i64)
            == Some(i64::from(settings.audio.channels));
    if !audio_matches {
        return Some("audio settings mismatch");
    }
    if !video_negotiated(options) {
        return None;
    }
    if capabilities.get("FPS").and_then(Value::as_i64) != Some(i64::from(settings.video.fps)) {
        return Some("video frame rate mismatch");
    }
    let compressed = capabilities.get("COMP").and_then(Value::as_i64) == Some(1);
    let (output_bpp, output_bayer) =
        super::super::video::negotiated_output_format(settings, options, compressed);
    if capabilities.get("BPP").and_then(Value::as_i64) != Some(i64::from(output_bpp)) {
        return Some("video pixel format mismatch");
    }
    if capabilities.get("BAYER").and_then(Value::as_i64) != Some(i64::from(output_bayer)) {
        return Some("video Bayer format mismatch");
    }
    None
}

/// How long a listener that is about to return repeats its REJECT.
const REJECT_REPEAT_WINDOW: Duration = Duration::from_secs(1);

impl Listener<'_> {
    /// Send `reason` to the peer and record `detail` only in the local result.
    /// A listener that stops after it answers repeated requests for a moment, so
    /// a lost REJECT does not leave the initiator without the reason.
    pub(super) fn reject(
        &self,
        peer: SocketAddr,
        reason: &str,
        detail: &str,
        deadline: Instant,
    ) -> Result<(), SessionError> {
        let settings = self.settings;
        let rejection = build_session_control(
            settings,
            MESG_REJECT,
            &settings.network.local_ip,
            &settings.network.remote_ip,
            reason,
            None,
        )
        .map_err(|error| SessionError::ControlHandshake(error.to_string()))?;
        if !self.answer_quickconn(peer, &rejection, deadline)? {
            return Ok(());
        }
        {
            let mut result = lock_unpoison(self.shared);
            push_bounded(&mut result.messages_sent, "/MESG_REJECT".into());
            result.rejected = true;
            result.reject_text = detail.into();
        }
        if waits_on(self.options) {
            return self.drop_waiting_repeats(peer);
        }
        let until = Instant::now() + REJECT_REPEAT_WINDOW;
        // The refusal stands however this window ends.
        while self
            .receive(Some(peer), until, &["/MESG_QUICKCONN"])
            .is_ok()
        {
            if send_control_datagram_or_drop(self.socket, &rejection, peer).unwrap_or(false) {
                record_sent(self.shared, "/MESG_REJECT");
            }
        }
        Ok(())
    }
}
