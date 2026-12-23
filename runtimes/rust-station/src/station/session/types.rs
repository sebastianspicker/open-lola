mod activity;
mod options;
mod preview;
use crate::config::{
    find_mode, load_camera_modes, AudioBackend, CameraMode, MediaTransportKind, StationSettings,
    VideoBackend,
};
use crate::shipped_ximea_ini;
use crate::station::recording_worker::{RecordingCounters, RecordingStatus};
use crate::station::sync::lock_unpoison;
use crate::station::SessionError;
pub use options::SessionOptions;
use preview::PreviewSlot;
pub use preview::VideoPreview;
#[cfg(any(feature = "gui", test))]
pub(crate) use preview::VideoPreviewUpdate;
use serde_json::Value;
use std::collections::{BTreeMap, VecDeque};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

/// The station's explicit relationship to its LoLa peer.
///
/// `SessionOptions` retains its string field for settings/profile compatibility,
/// but all session entry points parse it before opening sockets.  This prevents
/// a misspelled role from silently becoming a loopback session.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PeerRole {
    Loopback,
    Remote,
    Listen,
}

impl PeerRole {
    pub fn parse(value: &str) -> Result<Self, SessionError> {
        match value.trim().to_ascii_lowercase().as_str() {
            "loopback" => Ok(Self::Loopback),
            "remote" => Ok(Self::Remote),
            "listen" => Ok(Self::Listen),
            _ => Err(SessionError::Configuration(format!(
                "unknown peer mode `{value}`; expected loopback, remote, or listen"
            ))),
        }
    }

    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Loopback => "loopback",
            Self::Remote => "remote",
            Self::Listen => "listen",
        }
    }
}

/// Shortest time between two activity snapshots from the stream loop.
const ACTIVITY_INTERVAL: Duration = Duration::from_millis(50);

/// Serialize loopback sessions so parallel tests do not thrash ephemeral UDP ports on Windows.
pub(super) fn session_lock() -> &'static Mutex<()> {
    static LOCK: OnceLock<Mutex<()>> = OnceLock::new();
    LOCK.get_or_init(|| Mutex::new(()))
}

#[derive(Debug, Clone, Default)]
pub struct SessionRuntimeControl {
    cancelled: Arc<AtomicBool>,
    commands: Arc<Mutex<VecDeque<String>>>,
    /// Chat from the peer that the viewer has not taken yet.
    received_chat: Arc<Mutex<VecDeque<String>>>,
    phase: Arc<std::sync::atomic::AtomicU8>,
    active: Arc<Mutex<RuntimeActivity>>,
    activity_published: Arc<Mutex<Option<Instant>>>,
    /// Whether a viewer is attached; without one no picture is kept.
    preview_enabled: Arc<AtomicBool>,
    latest_local_video: PreviewSlot,
    latest_remote_video: PreviewSlot,
}

#[cfg(test)]
#[path = "types/tests.rs"]
mod tests;

#[derive(Debug, Clone, Copy, Default)]
pub struct RuntimeActivity {
    pub audio_backend: Option<AudioBackend>,
    pub video_backend: Option<VideoBackend>,
    pub transport: Option<MediaTransportKind>,
    pub synthetic: bool,
    pub media_frames_sent: u64,
    pub media_frames_received: u64,
    pub video_frames_sent: u64,
    pub video_frames_received: u64,
    pub audio_frames_sent: u64,
    pub audio_frames_received: u64,
    /// Observed native audio underruns/overruns; absent for uninstrumented backends.
    pub audio_device_xruns: Option<u64>,
    pub audio_deadline_misses: u64,
    pub audio_skipped_deadlines: u64,
    pub audio_max_lateness_us: u64,
    pub audio_lateness_p95_upper_us: Option<u64>,
    pub video_queue_age_p95_upper_us: Option<u64>,
    pub video_max_queue_age_us: u64,
    pub video_stale_drops: u64,
    pub video_backpressure_drops: u64,
    pub video_deadline_drops: u64,
    /// Completed video frames rejected before presentation or accounting.
    pub video_malformed_drops: u64,
    pub audio_malformed_drops: u64,
    /// Recording health; absent when nothing is recorded.
    pub recording: Option<RecordingCounters>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SessionPhase {
    Idle,
    Checking,
    Negotiating,
    Streaming,
    Stopping,
}

impl SessionRuntimeControl {
    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::Release);
    }

    pub fn is_cancelled(&self) -> bool {
        self.cancelled.load(Ordering::Acquire)
    }

    pub fn send(&self, command: String) -> Result<(), String> {
        let mut commands = lock_unpoison(&self.commands);
        if commands.len() >= 64 {
            return Err("control queue is full".into());
        }
        commands.push_back(command);
        Ok(())
    }

    pub(super) fn drain(&self) -> Vec<String> {
        lock_unpoison(&self.commands).drain(..).collect()
    }

    /// Chat that the session ended without sending.
    pub(crate) fn take_unsent_chat(&self) -> Vec<String> {
        self.drain()
            .iter()
            .filter_map(|command| command.strip_prefix("chat:").map(String::from))
            .collect()
    }

    /// Keeps the newest messages; locked only when one arrives or is taken.
    pub(super) fn push_received_chat(&self, text: &str) {
        let mut received = lock_unpoison(&self.received_chat);
        if received.len() >= crate::station::bounded::MAX_HISTORY_ITEMS {
            received.pop_front();
        }
        received.push_back(text.into());
    }

    pub(crate) fn take_received_chat(&self) -> Vec<String> {
        std::mem::take(&mut *lock_unpoison(&self.received_chat)).into()
    }

    pub fn phase(&self) -> SessionPhase {
        match self.phase.load(Ordering::Acquire) {
            1 => SessionPhase::Checking,
            2 => SessionPhase::Negotiating,
            3 => SessionPhase::Streaming,
            4 => SessionPhase::Stopping,
            _ => SessionPhase::Idle,
        }
    }

    pub fn activity(&self) -> RuntimeActivity {
        *lock_unpoison(&self.active)
    }

    /// Attaches a viewer: pictures are kept from now on.
    #[doc(hidden)]
    pub fn enable_preview(&self) {
        self.preview_enabled.store(true, Ordering::Release);
    }

    /// Latest video received from the peer (the remote slot).
    pub fn latest_video(&self) -> Option<VideoPreview> {
        preview::latest(&self.latest_remote_video)
    }

    /// Versioned view of the video received from the peer.
    #[cfg(any(feature = "gui", test))]
    pub(crate) fn latest_video_update(&self, generation: Option<u64>) -> VideoPreviewUpdate {
        preview::update(&self.latest_remote_video, generation)
    }

    /// Versioned view of the local capture preview.
    #[cfg(any(feature = "gui", test))]
    pub(crate) fn latest_local_video_update(&self, generation: Option<u64>) -> VideoPreviewUpdate {
        preview::update(&self.latest_local_video, generation)
    }

    pub(crate) fn publish_local_video(&self, width: u32, height: u32, pixels: &[u8], format: &str) {
        if self.preview_enabled.load(Ordering::Acquire) {
            preview::publish(&self.latest_local_video, width, height, pixels, format);
        }
    }

    #[doc(hidden)]
    pub fn publish_remote_video(&self, width: u32, height: u32, pixels: &[u8], format: &str) {
        if self.preview_enabled.load(Ordering::Acquire) {
            preview::publish(&self.latest_remote_video, width, height, pixels, format);
        }
    }

    /// Drops both previews so a finished session never shows a frozen frame.
    pub fn clear_video(&self) {
        *lock_unpoison(&self.latest_local_video) = None;
        *lock_unpoison(&self.latest_remote_video) = None;
    }

    pub(super) fn set_activity(&self, result: &SessionResult) {
        *lock_unpoison(&self.active) = RuntimeActivity::from_result(result);
    }

    /// `set_activity` for the stream loop: snapshots are read a few times a second,
    /// so most passes publish nothing.
    pub(super) fn refresh_activity(&self, result: &SessionResult) {
        let mut published = lock_unpoison(&self.activity_published);
        if published.is_some_and(|at| at.elapsed() < ACTIVITY_INTERVAL) {
            return;
        }
        *published = Some(Instant::now());
        self.set_activity(result);
    }

    pub(super) fn set_phase(&self, phase: SessionPhase) {
        let value = match phase {
            SessionPhase::Idle => 0,
            SessionPhase::Checking => 1,
            SessionPhase::Negotiating => 2,
            SessionPhase::Streaming => 3,
            SessionPhase::Stopping => 4,
        };
        self.phase.store(value, Ordering::Release);
    }
}

pub(super) fn session_cancelled(options: &SessionOptions) -> bool {
    options
        .runtime_control
        .as_ref()
        .is_some_and(SessionRuntimeControl::is_cancelled)
}

#[derive(Debug, Clone, Default)]
pub struct SessionResult {
    pub states: Vec<String>,
    pub messages_sent: Vec<String>,
    pub messages_received: Vec<String>,
    /// Every control message received; `messages_received` keeps only the latest few.
    pub control_messages_received: u64,
    pub media_frames_sent: u64,
    pub media_frames_received: u64,
    pub video_frames_sent: u64,
    pub video_frames_received: u64,
    pub audio_frames_sent: u64,
    pub audio_frames_received: u64,
    pub capabilities: BTreeMap<String, Value>,
    pub bounce_back: Option<bool>,
    pub chat_messages: Vec<String>,
    pub audio_signal_active: Option<bool>,
    pub rejected: bool,
    pub reject_text: String,
    /// The last unexpected sender a waiting listener ignored.
    pub ignored_sender: Option<String>,
    pub compression_used: bool,
    pub jpeg_decoded_ok: bool,
    pub camera_mode_id: String,
    pub stream_frames: u32,
    pub camera_backend: String,
    pub audio_backend: String,
    pub media_transport: String,
    pub ok: bool,
    pub error: String,
    /// Typed terminal failure. `error` remains for CLI/JSON compatibility.
    pub failure: Option<SessionError>,
    pub preview_paths: Vec<String>,
    pub record_paths: Vec<String>,
    /// Recording health; absent when nothing is recorded.
    pub recording: Option<RecordingStatus>,
    pub network_monitor: BTreeMap<String, i64>,
    pub network_monitor_report: Value,
    pub color_applied: bool,
    pub bayer_applied: bool,
    pub test_signal_applied: bool,
    pub test_signal_mode: String,
    pub reachable: Option<bool>,
    pub rtt_ms: Option<f64>,
    pub raw_plane_used: bool,
    pub peer_mode: String,
    /// Audio timing observations made by the deadline-first stream loop.
    /// Observed native audio underruns/overruns; absent for uninstrumented backends.
    pub audio_device_xruns: Option<u64>,
    /// Latency the audio driver granted; absent when it does not say.
    pub audio_input_latency_ms: Option<f64>,
    pub audio_output_latency_ms: Option<f64>,
    /// The camera's own frame rate; absent when it is the requested one.
    pub camera_frame_rate: Option<f64>,
    pub audio_deadline_misses: u64,
    pub audio_skipped_deadlines: u64,
    pub audio_max_lateness_us: u64,
    pub audio_lateness_p95_upper_us: Option<u64>,
    pub video_queue_age_p95_upper_us: Option<u64>,
    pub video_max_queue_age_us: u64,
    pub video_stale_drops: u64,
    pub video_backpressure_drops: u64,
    pub video_deadline_drops: u64,
    /// Completed video frames rejected before presentation or accounting.
    pub video_malformed_drops: u64,
    /// Received video frames discarded because a newer frame was already admitted.
    pub video_out_of_order_drops: u64,
    /// Incomplete received frames dropped because a newer frame superseded them.
    pub video_superseded_incomplete_frames: u64,
    pub audio_malformed_drops: u64,
    /// Audio blocks serviced ahead of the wall clock by the capture device.
    pub audio_device_paced_services: u64,
    /// Capture blocks discarded to keep the device queue shallow.
    pub audio_capture_backlog_drops: u64,
    /// Capture waits that expired without a block.
    pub audio_capture_timeouts: u64,
    /// Audio datagrams dropped for a transient send fault or full buffer.
    pub audio_send_drops: u64,
    /// Receive sequence resynchronisations after a sender restart.
    pub audio_sequence_resyncs: u64,
    /// Media thread priority outcome, or why it was unavailable.
    pub realtime_priority: Option<String>,
    /// Cleanup failures retained alongside a primary session failure.
    pub cleanup_warnings: Vec<String>,
    /// Queued controls dropped at send time; informational, never a session failure.
    pub skipped_controls: Vec<String>,
}

impl SessionResult {
    /// Whether any audio or video frame was sent or received.
    pub fn media_flowed(&self) -> bool {
        self.audio_frames_sent
            + self.audio_frames_received
            + self.video_frames_sent
            + self.video_frames_received
            > 0
    }

    /// Whether the peer ended the session with `/MESG_DISCONNECT`.
    pub fn peer_disconnected(&self) -> bool {
        self.messages_received
            .iter()
            .any(|message| message == "/MESG_DISCONNECT")
    }
}

pub(super) fn stream_dims(full_w: u32, full_h: u32, options: &SessionOptions) -> (u32, u32) {
    let mut w = full_w;
    let mut h = full_h;
    if options.max_stream_width > 0 && w > options.max_stream_width {
        h = (h * options.max_stream_width / w).max(1);
        w = options.max_stream_width;
    }
    if options.max_stream_height > 0 && h > options.max_stream_height {
        w = (w * options.max_stream_height / h).max(1);
        h = options.max_stream_height;
    }
    (w.max(1), h.max(1))
}

pub(super) fn resolve_mode(
    settings: &StationSettings,
    options: &SessionOptions,
) -> Result<Option<CameraMode>, SessionError> {
    if !options.use_catalog_geometry {
        return Ok(None);
    }
    let (path, modes) = load_catalog(settings, options.catalog_path.as_deref())?;
    find_mode(&modes, &settings.video.camera_mode_id)
        .cloned()
        .map(Some)
        .ok_or_else(|| {
            SessionError::Configuration(format!(
                "camera mode `{}` is not present in {}",
                settings.video.camera_mode_id,
                path.display()
            ))
        })
}

/// The camera catalog a session reads, and where it came from.
pub(crate) fn load_catalog(
    settings: &StationSettings,
    path: Option<&Path>,
) -> Result<(PathBuf, Vec<CameraMode>), SessionError> {
    let path = path.map(Path::to_path_buf).unwrap_or_else(|| {
        if settings.video.catalog_file.is_empty() {
            shipped_ximea_ini()
        } else {
            PathBuf::from(&settings.video.catalog_file)
        }
    });
    let modes = load_camera_modes(&path).map_err(|error| {
        SessionError::Configuration(format!("load camera catalog {}: {error}", path.display()))
    })?;
    Ok((path, modes))
}
