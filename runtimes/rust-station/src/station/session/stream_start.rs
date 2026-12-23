//! Facts both roles record when their media stream starts.

use super::{SessionOptions, SessionPhase, SessionResult};
use crate::config::StationSettings;
use crate::station::monitor::NetworkMonitor;

pub(super) fn record_stream_start(
    result: &mut SessionResult,
    monitor: &mut NetworkMonitor,
    settings: &StationSettings,
    options: &SessionOptions,
    npcap: bool,
) {
    result.media_transport = if npcap { "npcap" } else { "udp" }.into();
    result.raw_plane_used = npcap;
    monitor.local_fps_settings = f64::from(settings.video.fps);
    monitor.audio_period_ms = f64::from(settings.audio.buffer_samples) * 1000.0
        / f64::from(settings.audio.sample_rate.max(1));
    if let Some(control) = options.runtime_control.as_ref() {
        control.set_phase(SessionPhase::Streaming);
    }
}
