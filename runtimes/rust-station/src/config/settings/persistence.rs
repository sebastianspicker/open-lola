use super::types::*;
use super::{
    MAX_AUDIO_PCM_BYTES, MAX_FRAME_BYTES, MAX_NPCAP_PACKET_SIZE, MAX_SESSION_QUEUE_BYTES,
    SETTINGS_SCHEMA_VERSION,
};
use crate::protocol::{MediaSettings as ProtocolMediaSettings, MAX_FRAME_RATE};
use serde::{Deserialize, Deserializer};
use std::fmt;
use std::fs;
use std::net::Ipv4Addr;
use std::path::Path;
use thiserror::Error;

// Unknown keys are rejected (a typo must not silently fall back to a default). Every
// key the GUI writes is a field of these structs, so saved files keep loading.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SettingsWire {
    #[serde(default)]
    schema_version: u32,
    #[serde(default)]
    audio: AudioSettings,
    #[serde(default)]
    video: VideoSettings,
    #[serde(default)]
    network: NetworkSettings,
    #[serde(default)]
    recording: RecordingSettings,
}

impl<'de> Deserialize<'de> for StationSettings {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let wire = SettingsWire::deserialize(deserializer)?;
        // Version 0/1 had string backends. Their enum deserializers accept all
        // shipped spellings, and `auto` normalizes to the explicit backend on
        // the next save.
        if wire.schema_version > SETTINGS_SCHEMA_VERSION {
            return Err(serde::de::Error::custom(format!(
                "settings schema {} is newer than supported schema {SETTINGS_SCHEMA_VERSION}",
                wire.schema_version
            )));
        }
        let mut audio = wire.audio;
        if audio.input_device.is_empty() {
            audio.input_device.clone_from(&audio.device);
        }
        if audio.output_device.is_empty() {
            audio.output_device.clone_from(&audio.device);
        }
        audio.device.clear();

        let mut network = wire.network;
        if network.pcap_device.is_empty() {
            network.pcap_device.clone_from(&network.nic_name);
        }
        network.nic_name.clear();
        if network.raw_media_plane || network.use_raw_pcap {
            network.media_transport = MediaTransportKind::Npcap;
        }
        network.raw_media_plane = false;
        network.use_raw_pcap = false;
        let mut video = wire.video;
        read_wide_bpp_as_sent(&mut video);
        if network.receive_queue_depth > 0 {
            network.audio_receive_queue_depth = network.receive_queue_depth;
            network.video_receive_queue_depth = network.receive_queue_depth;
        }
        if network.receive_prefill > 0 {
            network.audio_receive_prefill = network.receive_prefill;
            network.video_receive_prefill = network.receive_prefill;
            // The legacy setting had no depth of its own to keep the prefill within.
            for depth in [
                &mut network.audio_receive_queue_depth,
                &mut network.video_receive_queue_depth,
            ] {
                *depth = (*depth).max(network.receive_prefill);
            }
        }
        // The legacy UI used zero to request minimum latency.
        network.audio_receive_queue_depth = network.audio_receive_queue_depth.max(1);
        network.video_receive_queue_depth = network.video_receive_queue_depth.max(1);
        network.receive_queue_depth = 0;
        network.receive_prefill = 0;
        Ok(Self {
            schema_version: SETTINGS_SCHEMA_VERSION,
            audio,
            video,
            network,
            recording: wire.recording,
        })
    }
}

/// 16 and 32 bits per pixel were accepted once, but went out as 8 and 24.
fn read_wide_bpp_as_sent(video: &mut VideoSettings) {
    let sent = match video.bpp {
        16 => 8,
        32 => 24,
        _ => return,
    };
    eprintln!(
        "settings: video bpp {} is read as {sent}, which is what was sent",
        video.bpp
    );
    video.bpp = sent;
}

impl StationSettings {
    /// The media fields a QUICKCONN carries for these settings.
    pub(crate) fn protocol_media(&self) -> ProtocolMediaSettings {
        ProtocolMediaSettings {
            sample_rate: self.audio.sample_rate,
            bits_per_sample: u32::from(self.audio.bits_per_sample),
            channels: u32::from(self.audio.channels),
            fps: self.video.fps,
            bits_per_pixel: self.video.bpp,
            width: self.video.width,
            height: self.video.height,
            compression: u32::from(self.video.compression),
            bayer: self.video.bayer,
        }
    }

    pub fn validate(&self) -> Result<(), SettingsError> {
        let audio_bytes = validate_audio(&self.audio)?;
        let frame_bytes = validate_video(&self.video)?;
        validate_network(&self.network)?;
        validate_receive_queues(&self.network, audio_bytes, frame_bytes)?;
        validate_recording(&self.recording)?;
        // Last, so that the checks above name their field first.
        self.protocol_media()
            .validate()
            .map_err(|error| SettingsError::Validation(error.to_string()))
    }
}

fn validate_audio(a: &AudioSettings) -> Result<u64, SettingsError> {
    if !(8_000..=384_000).contains(&a.sample_rate) {
        return Err(SettingsError::Validation(
            "audio sample_rate must be 8000..=384000".into(),
        ));
    }
    if !(1..=64).contains(&a.channels) {
        return Err(SettingsError::Validation(
            "audio channels must be 1..=64".into(),
        ));
    }
    if u32::from(a.channels).saturating_add(a.input_offset) > 64 {
        return Err(SettingsError::Validation(
            "audio input_offset plus channels must not exceed 64".into(),
        ));
    }
    if !matches!(a.bits_per_sample, 8 | 16 | 24 | 32) {
        return Err(SettingsError::Validation(
            "audio bits_per_sample must be 8, 16, 24, or 32".into(),
        ));
    }
    if a.buffer_samples == 0 {
        return Err(SettingsError::Validation(
            "audio buffer_samples must be greater than zero".into(),
        ));
    }
    if !(1..=2).contains(&a.tx_audio_level) {
        return Err(SettingsError::Validation(
            "audio tx_audio_level must be 1 (0 dB) or 2 (+6 dB)".into(),
        ));
    }
    let audio_bytes =
        u64::from(a.buffer_samples) * u64::from(a.channels) * u64::from(a.bits_per_sample / 8);
    if audio_bytes > MAX_AUDIO_PCM_BYTES {
        return Err(SettingsError::Validation(format!(
            "audio callback payload exceeds the {MAX_AUDIO_PCM_BYTES}-byte LoLa audio payload capacity"
        )));
    }
    Ok(audio_bytes)
}

fn validate_video(v: &VideoSettings) -> Result<u64, SettingsError> {
    if v.width == 0 || v.height == 0 || v.fps == 0 {
        return Err(SettingsError::Validation(
            "video width, height, and fps must be greater than zero".into(),
        ));
    }
    if v.fps > MAX_FRAME_RATE {
        return Err(SettingsError::Validation(format!(
            "video fps must not exceed {MAX_FRAME_RATE}"
        )));
    }
    if !matches!(v.bpp, 8 | 24) {
        return Err(SettingsError::Validation(
            "video bpp must be 8 or 24".into(),
        ));
    }
    if !crate::video::JPEG_QUALITY_RANGE.contains(&v.jpeg_quality) {
        return Err(SettingsError::Validation(
            "video jpeg_quality must be 1..=100".into(),
        ));
    }
    if !matches!(v.bayer, 0 | 1) {
        return Err(SettingsError::Validation(
            "video bayer must be 0 or 1".into(),
        ));
    }
    if !matches!(
        v.bayer_pattern.trim().to_ascii_uppercase().as_str(),
        "BGGR" | "RGGB" | "GBRG" | "GRBG"
    ) {
        return Err(SettingsError::Validation(
            "video bayer_pattern must be BGGR, RGGB, GBRG, or GRBG".into(),
        ));
    }
    if v.backend == VideoBackend::V4l2 {
        let mono = matches!(
            v.pixel_format.to_ascii_uppercase().as_str(),
            "GREY" | "GRAY8" | "MONO8"
        );
        if v.bayer != 0 || (!v.pixel_format.is_empty() && v.bpp != if mono { 8 } else { 24 }) {
            return Err(SettingsError::Validation(
                "V4L2 requires bayer=0 and bpp matching conversion output (GREY=8, color=24)"
                    .into(),
            ));
        }
    }
    let frame_bytes = u64::from(v.width) * u64::from(v.height) * u64::from(v.bpp / 8);
    if frame_bytes > MAX_FRAME_BYTES {
        return Err(SettingsError::Validation(
            "video frame exceeds the 16 MiB protocol limit".into(),
        ));
    }
    Ok(frame_bytes)
}

fn validate_network(network: &NetworkSettings) -> Result<(), SettingsError> {
    validate_network_packet_and_ports(network)?;
    validate_network_addresses(network)?;
    validate_network_options(network)
}

fn validate_network_packet_and_ports(network: &NetworkSettings) -> Result<(), SettingsError> {
    if !(128..=8_192).contains(&network.video_packet_size) {
        return Err(SettingsError::Validation(
            "network video_packet_size must be 128..=8192".into(),
        ));
    }
    if network.media_transport == MediaTransportKind::Npcap {
        check_npcap_packet_size(network.video_packet_size)?;
    }
    let ports = [network.control_port, network.audio_port, network.video_port];
    if ports.contains(&0) {
        return Err(SettingsError::Validation(
            "network control, audio, and video ports must be nonzero".into(),
        ));
    }
    if ports[0] == ports[1] || ports[0] == ports[2] || ports[1] == ports[2] {
        return Err(SettingsError::Validation(
            "network control, audio, and video ports must be distinct".into(),
        ));
    }
    if !(0..=i64::from(u32::MAX)).contains(&network.session_id) {
        return Err(SettingsError::Validation(
            "network session_id must fit in an unsigned 32-bit SID".into(),
        ));
    }
    Ok(())
}

/// Npcap sends each packet as one Ethernet frame; only the UDP stack fragments.
pub(crate) fn check_npcap_packet_size(size: u32) -> Result<(), SettingsError> {
    if size > MAX_NPCAP_PACKET_SIZE {
        return Err(SettingsError::Validation(format!(
            "network video_packet_size {size} exceeds the {MAX_NPCAP_PACKET_SIZE}-byte limit of Npcap; lower it or use UDP, which accepts up to 8192"
        )));
    }
    Ok(())
}

fn validate_network_addresses(network: &NetworkSettings) -> Result<(), SettingsError> {
    let bind_ip = parse_ipv4("bind_ip", &network.bind_ip)?;
    let local_ip = parse_ipv4("local_ip", &network.local_ip)?;
    let remote_ip = parse_ipv4("remote_ip", &network.remote_ip)?;
    if local_ip.is_unspecified() || local_ip.is_multicast() || local_ip.is_broadcast() {
        return Err(SettingsError::Validation(
            "network local_ip must identify a usable IPv4 interface".into(),
        ));
    }
    if remote_ip.is_unspecified() || remote_ip.is_multicast() || remote_ip.is_broadcast() {
        return Err(SettingsError::Validation(
            "network remote_ip must identify a usable IPv4 peer".into(),
        ));
    }
    if !bind_ip.is_unspecified() && bind_ip != local_ip {
        return Err(SettingsError::Validation(
            "network bind_ip must be 0.0.0.0 or match local_ip".into(),
        ));
    }
    Ok(())
}

fn validate_network_options(network: &NetworkSettings) -> Result<(), SettingsError> {
    if !network.peer_silence_timeout_secs.is_finite()
        || !(0.0..=3_600.0).contains(&network.peer_silence_timeout_secs)
    {
        return Err(SettingsError::Validation(
            "network peer_silence_timeout_secs must be 0..=3600 (0 disables)".into(),
        ));
    }
    if network
        .vlan_tag
        .is_some_and(|tag| !(1..=4_094).contains(&tag))
    {
        return Err(SettingsError::Validation(
            "network vlan_tag must be 1..=4094 when set".into(),
        ));
    }
    if network.media_transport == MediaTransportKind::Npcap && network.pcap_device.trim().is_empty()
    {
        return Err(SettingsError::Validation(
            "network pcap_device must name an explicit adapter for Npcap".into(),
        ));
    }
    if network.reachability_timeout_ms == 0 {
        return Err(SettingsError::Validation(
            "network reachability_timeout_ms must be greater than zero".into(),
        ));
    }
    Ok(())
}

fn validate_receive_queues(
    network: &NetworkSettings,
    audio_bytes: u64,
    frame_bytes: u64,
) -> Result<(), SettingsError> {
    for (kind, depth, prefill) in [
        (
            "audio",
            network.audio_receive_queue_depth,
            network.audio_receive_prefill,
        ),
        (
            "video",
            network.video_receive_queue_depth,
            network.video_receive_prefill,
        ),
    ] {
        if !(1..=4096).contains(&depth) {
            return Err(SettingsError::Validation(format!(
                "network {kind}_receive_queue_depth must be 1..=4096"
            )));
        }
        if prefill > depth {
            return Err(SettingsError::Validation(format!(
                "network {kind}_receive_prefill must not exceed its queue depth"
            )));
        }
    }
    let queue_bytes = audio_bytes * u64::from(network.audio_receive_queue_depth)
        + frame_bytes * u64::from(network.video_receive_queue_depth);
    if queue_bytes > MAX_SESSION_QUEUE_BYTES {
        return Err(SettingsError::Validation(
            "configured receive queues exceed the 256 MiB session budget".into(),
        ));
    }
    Ok(())
}

fn validate_recording(recording: &RecordingSettings) -> Result<(), SettingsError> {
    if !matches!(
        recording.mode.trim().to_ascii_lowercase().as_str(),
        "av" | "audio" | "video"
    ) {
        return Err(SettingsError::Validation(
            "recording mode must be av, audio, or video".into(),
        ));
    }
    if !matches!(
        recording.video_format.trim().to_ascii_lowercase().as_str(),
        "jpg" | "jpeg" | "png" | "bmp" | "raw" | "bin"
    ) {
        return Err(SettingsError::Validation(
            "recording video_format must be jpg, jpeg, png, bmp, raw, or bin".into(),
        ));
    }
    if recording.enabled && recording.path.trim().is_empty() {
        return Err(SettingsError::Validation(
            "recording path must be set when recording is enabled".into(),
        ));
    }
    Ok(())
}

fn parse_ipv4(field: &str, value: &str) -> Result<Ipv4Addr, SettingsError> {
    value.parse().map_err(|_| {
        SettingsError::Validation(format!("network {field} must be a numeric IPv4 address"))
    })
}

pub fn default_settings() -> StationSettings {
    StationSettings::default()
}

#[derive(Debug, Error)]
pub enum SettingsError {
    #[error("io: {0}")]
    Io(#[from] std::io::Error),
    #[error("json: {0}")]
    Json(#[from] serde_json::Error),
    #[error("invalid settings: {0}")]
    Validation(String),
}

pub fn load_settings(path: impl AsRef<Path>) -> Result<StationSettings, SettingsError> {
    let text = crate::config::file_store::read_text(path.as_ref())?;
    let settings: StationSettings = serde_json::from_str(&text)?;
    settings.validate()?;
    Ok(settings)
}

pub fn save_settings(
    path: impl AsRef<Path>,
    settings: &StationSettings,
) -> Result<(), SettingsError> {
    settings.validate()?;
    if let Some(parent) = path.as_ref().parent() {
        fs::create_dir_all(parent)?;
    }
    crate::config::file_store::atomic_write(
        path.as_ref(),
        serde_json::to_string_pretty(settings)?.as_bytes(),
    )?;
    Ok(())
}

impl fmt::Display for AudioBackend {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::PortAudioAsio => "port_audio_asio",
            Self::Alsa => "alsa",
            Self::Diagnostic => "diagnostic",
        })
    }
}

impl fmt::Display for VideoBackend {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::Ximea => "ximea",
            Self::V4l2 => "v4l2",
            Self::MediaFoundation => "mediafoundation",
            Self::Diagnostic => "diagnostic",
        })
    }
}
