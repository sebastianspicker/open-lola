//! Plain-word views of a session for the window: state labels, the live
//! counters line and why a session ended.

use super::signal_desk::value_u64;
use super::{SessionPhase, StationUIController};
use serde_json::Value;

const MAX_NOTICE_CHARS: usize = 512;

/// `text` cut to `limit` characters, with control and text-direction characters
/// replaced, so that text from a peer cannot disguise itself.
pub fn printable(text: &str, limit: usize) -> String {
    text.chars()
        .take(limit)
        .map(|c| match c {
            '\u{200b}'..='\u{200f}' | '\u{2028}'..='\u{202e}' | '\u{2066}'..='\u{2069}' => '?',
            c if c.is_control() => '?',
            c => c,
        })
        .collect()
}

/// The header's words for a running session; nothing while none runs.
pub fn session_state_label(running: bool, status: &str, peer_mode: &str) -> Option<String> {
    running.then(|| match status {
        "streaming" => "● LIVE".into(),
        "connecting" if peer_mode == "listen" => "Waiting for a peer".into(),
        "connecting" => "Connecting".into(),
        "disconnecting" => "Stopping".into(),
        other => printable(other, MAX_NOTICE_CHARS),
    })
}

/// The workflow phase in one word; live only once media streams.
pub fn phase_word(phase: SessionPhase, status: &str) -> &'static str {
    match phase {
        SessionPhase::Setup => "SETUP",
        SessionPhase::Ready => "READY",
        SessionPhase::Review => "REVIEW",
        SessionPhase::Live => match status {
            "streaming" => "LIVE",
            "disconnecting" => "STOPPING",
            _ => "STARTING",
        },
    }
}

/// Frames sent so far, wherever the report keeps them.
pub fn live_counts_line(report: &Value) -> String {
    format!(
        "vf_sent={} af_sent={} status={}",
        value_u64(report, "video_frames_sent").unwrap_or(0),
        value_u64(report, "audio_frames_sent").unwrap_or(0),
        report.get("status").and_then(Value::as_str).unwrap_or("?"),
    )
}

/// The failure a report describes, if it describes one.
fn failure_of(report: &Value) -> Option<String> {
    let error = report.get("error").and_then(Value::as_str).unwrap_or("");
    let error = if report.get("rejected").and_then(Value::as_bool) == Some(true) {
        format!("peer rejected the session: {error}")
    } else if error.is_empty() {
        return None;
    } else if let Some(category) = report.get("failure_category").and_then(Value::as_str) {
        format!("{category}: {error}")
    } else {
        error.into()
    };
    Some(printable(&error, MAX_NOTICE_CHARS))
}

impl StationUIController {
    /// Why the last session or start failed; cleared by the next start.
    pub fn session_error(&self) -> Option<&str> {
        self.session_error.as_deref()
    }

    /// Log lines not yet shown, each returned once.
    pub fn take_notices(&mut self) -> Vec<String> {
        std::mem::take(&mut self.notices)
    }

    /// The absolute folder the running session records into.
    pub fn recording_folder(&self) -> Option<std::path::PathBuf> {
        let recording = &self.settings.recording;
        (self.live.is_running() && recording.enabled).then(|| {
            std::path::absolute(&recording.path).unwrap_or_else(|_| recording.path.clone().into())
        })
    }

    pub(super) fn note_session_end(&mut self, report: &Value) {
        self.session_error = failure_of(report);
        if let Some(error) = &self.session_error {
            self.notices.push(format!("session failed: {error}"));
        }
        let mut warnings: Vec<String> = Vec::new();
        for key in ["warnings", "cleanup_warnings"] {
            let listed = report.get(key).and_then(Value::as_array);
            for warning in listed.into_iter().flatten().filter_map(Value::as_str) {
                let line = format!("warning: {}", printable(warning, MAX_NOTICE_CHARS));
                if !warnings.contains(&line) {
                    warnings.push(line);
                }
            }
        }
        self.notices.append(&mut warnings);
    }

    /// Keeps the reason of a refused start for the header; returns the message.
    pub(super) fn note_start_failure(&mut self, report: &Value) -> String {
        self.session_error = failure_of(report);
        match &self.session_error {
            Some(error) => format!("Session could not start: {error}"),
            None => "Session could not start".into(),
        }
    }
}
