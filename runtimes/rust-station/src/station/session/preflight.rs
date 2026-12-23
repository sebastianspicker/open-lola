//! Device preflight: prove the configured native devices open before the peer is committed.
//!
//! Handles are not carried into the session. Audio and camera are opened by later stages
//! with the negotiated geometry and on the stream thread, so threading the handles through
//! both roles would be a much larger change; a short validation open/close is used instead.
//! Diagnostic backends need no hardware, and loopback sessions stay as they were.

use super::backends::{SessionAudioBackend, SessionCameraBackend};
use super::types::stream_dims;
use super::SessionOptions;
use crate::config::{
    check_npcap_packet_size, AudioBackend, MediaTransportKind, StationSettings, VideoBackend,
};
use crate::protocol::{clamp_packet_size, FRAGMENT_HEADER_SIZE, MAX_MEDIA_FRAGMENT_COUNT};
use crate::station::SessionError;

fn needs_audio(options: &SessionOptions) -> bool {
    (options.stream_tx_audio || options.stream_rx_audio)
        && options.audio_backend != AudioBackend::Diagnostic
}

fn needs_camera(options: &SessionOptions) -> bool {
    options.stream_tx_video
        && !options.audio_only
        && options.camera_backend != VideoBackend::Diagnostic
}

/// Refuses saved or typed values the selected transport or audio backend cannot
/// honour, before anything is sent or opened.
pub(super) fn check_backend_settings(
    settings: &StationSettings,
    options: &SessionOptions,
) -> Result<(), SessionError> {
    let transport = options
        .media_transport
        .unwrap_or(settings.network.media_transport);
    if transport == MediaTransportKind::Npcap {
        check_npcap_packet_size(settings.network.video_packet_size)
            .map_err(|error| SessionError::Configuration(error.to_string()))?;
    }
    let audio_streams = options.stream_tx_audio || options.stream_rx_audio;
    if !audio_streams || options.audio_backend != AudioBackend::Alsa {
        return Ok(());
    }
    if settings.audio.input_offset != 0 {
        return Err(SessionError::Configuration(format!(
            "audio input_offset {} is not supported with ALSA, which always captures from the first channel; set it to 0",
            settings.audio.input_offset
        )));
    }
    if settings.audio.local_audio_loop {
        eprintln!("notice: audio local_audio_loop has no effect with ALSA");
    }
    Ok(())
}

/// Rejects an uncompressed video configuration whose frame needs more fragments than
/// the receiver accepts; such frames would be dropped on every send.
pub(super) fn check_video_fragment_limit(
    settings: &StationSettings,
    options: &SessionOptions,
) -> Result<(), SessionError> {
    let video = &settings.video;
    let (width, height) = stream_dims(video.width, video.height, options);
    check_frame_fragments(
        settings,
        options,
        (width, height),
        video.bpp,
        video.compression,
    )
}

/// The same for a frame of the size and format that the peer asked for.
pub(super) fn check_frame_fragments(
    settings: &StationSettings,
    options: &SessionOptions,
    (width, height): (u32, u32),
    bpp: u32,
    compressed: bool,
) -> Result<(), SessionError> {
    if !options.stream_tx_video || options.audio_only || compressed {
        return Ok(());
    }
    let bytes_per_pixel = if bpp >= 24 { 3 } else { 1 };
    // The serialized frame adds an 8-byte sequence/length header.
    let frame_bytes = u64::from(width) * u64::from(height) * bytes_per_pixel + 8;
    let packet_size = clamp_packet_size(settings.network.video_packet_size as usize);
    let capacity = (packet_size - FRAGMENT_HEADER_SIZE) as u64;
    let fragments = frame_bytes.div_ceil(capacity);
    if fragments > u64::from(MAX_MEDIA_FRAGMENT_COUNT) {
        return Err(SessionError::Configuration(format!(
            "a {width}x{height} uncompressed frame ({frame_bytes} bytes) needs {fragments} fragments at video packet size {packet_size}, above the receiver limit of {MAX_MEDIA_FRAGMENT_COUNT}; raise the video packet size, lower the resolution or enable compression"
        )));
    }
    Ok(())
}

/// Run the openers the session will need; the first failure is returned unchanged.
pub(super) fn preflight_with(
    options: &SessionOptions,
    open_audio: impl FnOnce() -> Result<(), SessionError>,
    open_camera: impl FnOnce() -> Result<(), SessionError>,
) -> Result<(), SessionError> {
    if options.is_loopback() {
        return Ok(());
    }
    if needs_audio(options) {
        open_audio()?;
    }
    if needs_camera(options) {
        open_camera()?;
    }
    Ok(())
}

/// Open and release the real audio and camera devices.
pub(super) fn preflight_devices(
    settings: &StationSettings,
    options: &SessionOptions,
) -> Result<(), SessionError> {
    preflight_with(
        options,
        || {
            let mut audio = SessionAudioBackend::open(settings, options)?;
            let _ = audio.stop();
            Ok(())
        },
        || {
            let mode = SessionCameraBackend::synthetic_mode(
                settings,
                settings.video.camera_mode_id.clone(),
            );
            let mut camera = SessionCameraBackend::open(settings, options, &mode)?;
            let _ = camera.stop();
            Ok(())
        },
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    fn lan_options(audio: AudioBackend, video: VideoBackend) -> SessionOptions {
        let mut options = SessionOptions::demo();
        options.peer_mode = "remote".into();
        options.audio_only = false;
        options.stream_tx_video = true;
        options.audio_backend = audio;
        options.camera_backend = video;
        options
    }

    #[test]
    fn a_failing_audio_open_is_returned_before_the_camera_is_tried() {
        let options = lan_options(AudioBackend::Alsa, VideoBackend::V4l2);
        let camera_tried = Cell::new(false);
        let error = preflight_with(
            &options,
            || Err(SessionError::AudioBackend("no such device".into())),
            || {
                camera_tried.set(true);
                Ok(())
            },
        )
        .unwrap_err();
        assert_eq!(error, SessionError::AudioBackend("no such device".into()));
        assert!(!camera_tried.get());
    }

    #[test]
    fn a_failing_camera_open_is_returned() {
        let options = lan_options(AudioBackend::Diagnostic, VideoBackend::V4l2);
        let error = preflight_with(
            &options,
            || panic!("diagnostic audio needs no hardware"),
            || Err(SessionError::VideoBackend("bad format".into())),
        )
        .unwrap_err();
        assert_eq!(error, SessionError::VideoBackend("bad format".into()));
    }

    #[test]
    fn diagnostic_backends_and_loopback_open_nothing() {
        let touched = Cell::new(0);
        let count = || {
            touched.set(touched.get() + 1);
            Ok(())
        };
        let diagnostic = lan_options(AudioBackend::Diagnostic, VideoBackend::Diagnostic);
        preflight_with(&diagnostic, count, count).unwrap();
        let mut loopback = lan_options(AudioBackend::Alsa, VideoBackend::V4l2);
        loopback.peer_mode = "loopback".into();
        preflight_with(&loopback, count, count).unwrap();
        assert_eq!(touched.get(), 0);
    }

    #[test]
    fn audio_only_sessions_skip_the_camera() {
        let mut options = lan_options(AudioBackend::Alsa, VideoBackend::V4l2);
        options.audio_only = true;
        preflight_with(&options, || Ok(()), || panic!("camera not needed")).unwrap();
    }

    #[cfg(not(windows))]
    #[test]
    fn real_preflight_reports_a_missing_native_audio_backend() {
        // PortAudio/ASIO cannot load off Windows, so the real opener fails deterministically.
        let options = lan_options(AudioBackend::PortAudioAsio, VideoBackend::Diagnostic);
        let settings = crate::config::default_settings();
        assert!(matches!(
            preflight_devices(&settings, &options),
            Err(SessionError::AudioBackend(_))
        ));
    }
}
