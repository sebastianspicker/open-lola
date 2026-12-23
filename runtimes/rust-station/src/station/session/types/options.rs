//! Options of one station session and their mapping from saved settings.

use super::{PeerRole, SessionRuntimeControl};
use crate::config::{
    AudioBackend, ColorSettings, MediaTransportKind, StationSettings, VideoBackend,
};
use crate::station::SessionError;
use std::path::PathBuf;

#[derive(Debug, Clone)]
pub struct SessionOptions {
    pub control_extras: bool,
    /// Mark a deliberate rejection diagnostic as its expected outcome.
    pub expected_rejection: bool,
    pub peer_reject: bool,
    pub stream_frames: u32,
    pub record: bool,
    pub record_dir: Option<PathBuf>,
    pub preview_dir: Option<PathBuf>,
    pub max_stream_width: u32,
    pub max_stream_height: u32,
    pub chat_text: String,
    pub catalog_path: Option<PathBuf>,
    pub use_catalog_geometry: bool,
    /// Frame rate to run a catalog mode at; `None` keeps the mode's maximum.
    pub frame_rate: Option<u32>,
    pub apply_color: bool,
    pub color_settings: Option<ColorSettings>,
    /// Persisted compatibility field, validated to [`PeerRole`] at session entry.
    pub peer_mode: String,
    pub duration_sec: Option<f64>,
    pub interleaved_av: bool,
    pub preview_all_frames: bool,
    pub media_transport: Option<MediaTransportKind>,
    pub pcap_device: Option<String>,
    pub precheck_reachable: Option<bool>,
    pub reachability_timeout_ms: Option<u32>,
    pub bayer_pattern: String,
    pub auto_bayer: bool,
    pub camera_backend: VideoBackend,
    pub audio_backend: AudioBackend,
    pub stream_tx_video: bool,
    pub stream_tx_audio: bool,
    pub stream_rx_video: bool,
    pub stream_rx_audio: bool,
    pub audio_only: bool,
    /// TX preamp: 1 = 0 dB, 2 = +6 dB.
    pub tx_audio_level: u8,
    /// When true, use centered crop+scale for aspect-preserving resize.
    pub use_centered_scale: bool,
    /// Test signal mode: "none" | "send" | "receive" | "both" (manual §4.12 SMPTE + 689/750 Hz).
    /// Only "send" and "both" change what this side does.
    pub test_signal_mode: String,
    /// When true (default), take global session lock for loopback port safety.
    pub serialize_loopback: bool,
    /// Keep the negotiated session alive until its runtime control is cancelled.
    pub(crate) persistent: bool,
    /// Shared cancellation and live-control queue for a persistent runtime.
    pub(crate) runtime_control: Option<SessionRuntimeControl>,
}

impl Default for SessionOptions {
    fn default() -> Self {
        Self::demo()
    }
}

impl SessionOptions {
    pub fn demo() -> Self {
        Self {
            control_extras: true,
            expected_rejection: false,
            peer_reject: false,
            stream_frames: 3,
            record: false,
            record_dir: None,
            preview_dir: None,
            max_stream_width: 160,
            max_stream_height: 120,
            chat_text: "hello-rusty-lola".into(),
            catalog_path: None,
            use_catalog_geometry: true,
            frame_rate: None,
            apply_color: true,
            color_settings: None,
            peer_mode: "loopback".into(),
            duration_sec: None,
            interleaved_av: false,
            preview_all_frames: false,
            media_transport: None,
            pcap_device: None,
            precheck_reachable: None,
            reachability_timeout_ms: None,
            bayer_pattern: "BGGR".into(),
            auto_bayer: true,
            camera_backend: VideoBackend::Diagnostic,
            audio_backend: AudioBackend::Diagnostic,
            stream_tx_video: true,
            stream_tx_audio: true,
            stream_rx_video: true,
            stream_rx_audio: true,
            audio_only: false,
            tx_audio_level: 1,
            use_centered_scale: true,
            test_signal_mode: "none".into(),
            serialize_loopback: true,
            persistent: false,
            runtime_control: None,
        }
    }
}

impl SessionOptions {
    /// Demo options with every value that has a saved setting taken from `settings`.
    /// Callers apply their own flags or fields on top.
    pub fn from_settings(settings: &StationSettings) -> Self {
        let video = &settings.video;
        let network = &settings.network;
        let recording = &settings.recording;
        Self {
            record: recording.enabled,
            record_dir: recording.enabled.then(|| PathBuf::from(&recording.path)),
            max_stream_width: video.width,
            max_stream_height: video.height,
            catalog_path: (!video.catalog_file.is_empty())
                .then(|| PathBuf::from(&video.catalog_file)),
            use_catalog_geometry: video.backend == VideoBackend::Ximea,
            media_transport: Some(network.media_transport),
            pcap_device: (!network.pcap_device.is_empty()).then(|| network.pcap_device.clone()),
            precheck_reachable: Some(network.precheck_reachable),
            reachability_timeout_ms: Some(network.reachability_timeout_ms),
            bayer_pattern: video.bayer_pattern.clone(),
            auto_bayer: video.auto_bayer,
            camera_backend: video.backend,
            audio_backend: settings.audio.backend,
            audio_only: video.audio_only,
            tx_audio_level: settings.audio.tx_audio_level,
            ..Self::demo()
        }
    }

    /// True for a loopback `peer_mode`, normalised the way `PeerRole::parse` does.
    pub fn is_loopback(&self) -> bool {
        PeerRole::parse(&self.peer_mode) == Ok(PeerRole::Loopback)
    }

    /// Validate an optional stream duration before it reaches a scheduler.
    pub fn validate_duration(&self) -> Result<(), SessionError> {
        if self
            .duration_sec
            .is_some_and(|duration| !duration.is_finite() || duration <= 0.0 || duration > 86400.0)
        {
            return Err(SessionError::Configuration(
                "duration_sec must be finite, greater than zero and at most 86400 seconds (24 hours) when set"
                    .into(),
            ));
        }
        Ok(())
    }

    /// True when the test signal replaces the outgoing audio and video.
    pub fn test_signal_send(&self) -> bool {
        matches!(
            self.test_signal_mode.to_ascii_lowercase().as_str(),
            "send" | "both"
        )
    }
}
