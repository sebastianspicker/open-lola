//! Compatibility facade for the GUI's live controls.
//!
//! Unlike the former two-frame batch loop, one `start` maps to one worker
//! lifecycle. The runtime owns the worker and exposes snapshots instead
//! of mutable UI-thread state.

use crate::config::{default_settings, StationSettings, VideoBackend};
use crate::station::bounded::push_bounded;
use crate::station::runtime::{
    EvidenceClassification, SessionConfig, SessionHandle, SessionRuntime, SessionSnapshot,
    SessionState,
};
use crate::station::session::SessionOptions;
#[cfg(feature = "gui")]
use crate::station::session::VideoPreviewUpdate;
use crate::station::sync::lock_unpoison;
use serde_json::{json, Map, Value};
use std::sync::Mutex;

/// Caller options win; the default options use catalog geometry only for XIMEA.
fn base_options(options: Option<SessionOptions>, settings: &StationSettings) -> SessionOptions {
    options.unwrap_or_else(|| {
        let mut options = SessionOptions::demo();
        options.use_catalog_geometry = settings.video.backend == VideoBackend::Ximea;
        options
    })
}

#[derive(Debug)]
struct LiveConfig {
    settings: StationSettings,
    continuous: bool,
    pending_chat: String,
    chat_history: Vec<String>,
    test_signal_mode: String,
}

/// Threaded station session runner retained for callers of the original UI API.
pub struct LiveStationService {
    runtime: SessionRuntime,
    handle: Mutex<Option<SessionHandle>>,
    config: Mutex<LiveConfig>,
}

impl LiveStationService {
    pub fn new(settings: Option<StationSettings>) -> Self {
        Self {
            runtime: SessionRuntime::new(),
            handle: Mutex::new(None),
            config: Mutex::new(LiveConfig {
                settings: settings.unwrap_or_else(default_settings),
                continuous: false,
                pending_chat: String::new(),
                chat_history: Vec::new(),
                test_signal_mode: "none".into(),
            }),
        }
    }

    pub fn is_running(&self) -> bool {
        self.runtime.is_active()
    }

    /// Runtime configuration is immutable while a lifecycle is active.
    pub fn update_settings(&self, settings: StationSettings) {
        if self.is_running() {
            return;
        }
        lock_unpoison(&self.config).settings = settings;
    }

    pub fn set_test_signals(&self, send: bool) {
        if self.is_running() {
            return;
        }
        lock_unpoison(&self.config).test_signal_mode = if send { "send" } else { "receive" }.into();
    }

    pub fn clear_test_signals(&self) {
        if self.is_running() {
            return;
        }
        lock_unpoison(&self.config).test_signal_mode = "none".into();
    }

    /// Queue a chat for the running session; only a queued one is remembered.
    pub fn send_chat(&self, text: &str) -> Result<(), String> {
        let text = text.trim();
        lock_unpoison(&self.handle)
            .as_ref()
            .ok_or_else(|| crate::station::SessionError::NotActive.to_string())?
            .send_control(format!("chat:{text}"))
            .map_err(|error| error.to_string())?;
        let mut config = lock_unpoison(&self.config);
        config.pending_chat = text.into();
        push_bounded(&mut config.chat_history, text.into());
        Ok(())
    }

    /// Chat that the ended session never sent.
    pub(crate) fn take_unsent_chat(&self) -> Vec<String> {
        lock_unpoison(&self.handle)
            .as_ref()
            .map_or_else(Vec::new, SessionHandle::take_unsent_chat)
    }

    /// Chat received from the peer since the last call.
    pub(crate) fn take_received_chat(&self) -> Vec<String> {
        lock_unpoison(&self.handle)
            .as_ref()
            .map_or_else(Vec::new, SessionHandle::take_received_chat)
    }

    #[cfg(feature = "gui")]
    pub(crate) fn enable_preview(&self) {
        self.runtime.enable_preview();
    }

    #[cfg(feature = "gui")]
    pub(crate) fn latest_local_video_update(&self, generation: Option<u64>) -> VideoPreviewUpdate {
        self.runtime.latest_local_video_update(generation)
    }

    #[cfg(feature = "gui")]
    pub(crate) fn latest_video_update(&self, generation: Option<u64>) -> VideoPreviewUpdate {
        self.runtime.latest_video_update(generation)
    }

    pub fn get_report(&self) -> Value {
        let snapshot = self.runtime.status_snapshot();
        let config = lock_unpoison(&self.config);
        let mut report = Map::new();
        report.insert("status".into(), json!(status_name(&snapshot)));
        report.insert("running".into(), json!(snapshot.is_active()));
        report.insert("continuous".into(), json!(config.continuous));
        report.insert(
            "segments".into(),
            json!(usize::from(snapshot.result.is_some())),
        );
        report.insert("pending_chat".into(), json!(config.pending_chat));
        report.insert("chat_history".into(), json!(config.chat_history));
        report.insert("controls".into(), json!(snapshot.controls));
        report.insert(
            "requested_audio_backend".into(),
            json!(snapshot.requested_audio_backend.to_string()),
        );
        report.insert(
            "active_audio_backend".into(),
            json!(snapshot
                .active_audio_backend
                .map(|backend| backend.to_string())),
        );
        report.insert(
            "requested_video_backend".into(),
            json!(snapshot.requested_video_backend.to_string()),
        );
        report.insert(
            "active_video_backend".into(),
            json!(snapshot
                .active_video_backend
                .map(|backend| backend.to_string())),
        );
        report.insert(
            "requested_transport".into(),
            json!(format!("{:?}", snapshot.requested_transport).to_ascii_lowercase()),
        );
        report.insert(
            "active_transport".into(),
            json!(snapshot
                .active_transport
                .map(|transport| format!("{transport:?}").to_ascii_lowercase())),
        );
        report.insert("counters".into(), json!(snapshot.counters));
        report.insert("warnings".into(), json!(snapshot.warnings));
        report.insert("negotiated_media".into(), json!(snapshot.negotiated_media));
        report.insert(
            "failure_category".into(),
            json!(snapshot.failure.as_ref().map(session_error_category)),
        );
        report.insert(
            "evidence".into(),
            json!(match snapshot.evidence {
                EvidenceClassification::Unknown => "unknown",
                EvidenceClassification::Synthetic => "synthetic",
                EvidenceClassification::NativeUnvalidated => "native_unvalidated",
            }),
        );
        if let Some(result) = snapshot.result {
            if let Value::Object(values) = result.to_json() {
                report.extend(values);
            }
        }
        if let Some(error) = snapshot.error {
            report.insert("error".into(), json!(error));
            report.insert("ok".into(), json!(false));
        }
        Value::Object(report)
    }

    /// Start exactly one session lifecycle in a worker. `continuous` remains a
    /// UI compatibility flag; it no longer causes reconnecting two-frame loops.
    pub fn start(
        &self,
        timeout: f64,
        stream_frames: u32,
        control_extras: bool,
        continuous: bool,
        options: Option<SessionOptions>,
    ) -> Result<(), String> {
        if self.is_running() {
            return Err("LiveStationService is already running".into());
        }
        let (settings, test_signal_mode) = {
            let mut config = lock_unpoison(&self.config);
            config.continuous = continuous;
            (config.settings.clone(), config.test_signal_mode.clone())
        };
        let mut options = base_options(options, &settings);
        options.control_extras = control_extras;
        options.stream_frames = stream_frames.max(1);
        options.camera_backend = settings.video.backend;
        options.audio_backend = settings.audio.backend;
        if test_signal_mode != "none" {
            options.test_signal_mode = test_signal_mode;
        }
        let handle = self
            .runtime
            .start(SessionConfig::new(settings, timeout, options))
            .map_err(|e| e.to_string())?;
        *lock_unpoison(&self.handle) = Some(handle);
        Ok(())
    }

    /// Stop the worker and wait at most `timeout` for the session to end.
    /// Returns true when it ended in time.
    pub fn stop_within(&self, timeout: std::time::Duration) -> bool {
        let Some(handle) = lock_unpoison(&self.handle).as_ref().cloned() else {
            return true;
        };
        handle.stop();
        handle.wait_inactive_until(std::time::Instant::now() + timeout)
    }

    /// Non-blocking stop signal suitable for the GUI update thread.
    pub fn request_stop(&self) -> Value {
        if let Some(handle) = lock_unpoison(&self.handle).as_ref() {
            handle.stop();
        }
        self.get_report()
    }
}

fn session_error_category(error: &crate::station::SessionError) -> &'static str {
    use crate::station::SessionError;
    match error {
        SessionError::AlreadyActive | SessionError::Configuration(_) | SessionError::NotActive => {
            "configuration"
        }
        SessionError::ControlHandshake(_) => "control_handshake",
        SessionError::Transport(_) => "transport",
        SessionError::AudioBackend(_) => "audio_backend",
        SessionError::VideoBackend(_) => "video_backend",
        SessionError::Protocol(_) => "protocol",
        SessionError::Timeout(_) => "timeout",
        SessionError::PeerDisconnect(_) => "peer_disconnect",
        SessionError::Cleanup(_) => "cleanup",
    }
}

fn status_name(snapshot: &SessionSnapshot) -> String {
    match snapshot.state {
        SessionState::Idle => "idle".into(),
        SessionState::Checking | SessionState::Negotiating => "connecting".into(),
        SessionState::Streaming => "streaming".into(),
        SessionState::Stopping => "disconnecting".into(),
        SessionState::Stopped => "disconnected".into(),
        SessionState::Rejected => "rejected".into(),
        SessionState::Failed => format!(
            "error:{}",
            snapshot.error.as_deref().unwrap_or("session_failed")
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn settings_with(backend: VideoBackend) -> StationSettings {
        let mut settings = default_settings();
        settings.video.backend = backend;
        settings
    }

    #[test]
    fn caller_options_keep_their_geometry_choice_for_v4l2() {
        let mut caller = SessionOptions::demo();
        caller.use_catalog_geometry = false;
        let options = base_options(Some(caller), &settings_with(VideoBackend::V4l2));
        assert!(!options.use_catalog_geometry);
    }

    #[test]
    fn default_options_use_catalog_geometry_only_for_ximea() {
        for (backend, expected) in [
            (VideoBackend::Ximea, true),
            (VideoBackend::V4l2, false),
            (VideoBackend::Diagnostic, false),
        ] {
            let options = base_options(None, &settings_with(backend));
            assert_eq!(options.use_catalog_geometry, expected, "{backend:?}");
        }
    }
}
