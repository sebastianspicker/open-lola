use super::capture::FramePacer;
use super::device_hints::{explain_alsa_failure, explain_v4l2_failure};
use super::SessionOptions;
use crate::audio::alsa::{AlsaAudio, AlsaConfig};
use crate::audio::{
    open_portaudio_strict, PortAudioConfig, PortAudioError, SoftwareAudio, StrictPortAudio,
};
use crate::config::{AudioBackend, CameraMode, StationSettings, VideoBackend};
use crate::station::SessionError;
use crate::video::mediafoundation::{MfCamera, MfConfig, MfShutdownHandle};
use crate::video::v4l2::{V4l2Camera, V4l2Cancellation, V4l2Config};
use crate::video::{open_ximea_strict, SoftwareCamera, StrictXimeaCamera, XimeaConfig};
use std::time::{Duration, Instant};

/// Failed grabs in a row after which a camera counts as broken.
const MAX_CONSECUTIVE_GRAB_ERRORS: u32 = 30;
/// Transient grab errors also give up this long after the first of the current run.
const MAX_GRAB_ERROR_RUN: Duration = Duration::from_secs(3);

/// Ends a camera wait from the stopping thread.
pub(super) enum CameraInterrupt {
    V4l2(V4l2Cancellation),
    MediaFoundation(MfShutdownHandle),
}

impl CameraInterrupt {
    pub(super) fn interrupt(&self) {
        match self {
            Self::V4l2(token) => token.cancel(),
            Self::MediaFoundation(handle) => handle.shutdown(),
        }
    }
}

pub(super) enum SessionCameraBackend {
    Diagnostic(SoftwareCamera),
    Ximea(StrictXimeaCamera, FramePacer),
    V4l2(V4l2Camera, FramePacer),
    MediaFoundation(MfCamera, FramePacer),
}

impl SessionCameraBackend {
    pub(super) fn synthetic_mode(settings: &StationSettings, mode_id: String) -> CameraMode {
        CameraMode {
            mode_id,
            vendor: "Software".into(),
            model: "Synthetic".into(),
            width: settings.video.width,
            height: settings.video.height,
            pixel_format: if settings.video.bpp >= 24 {
                "RGB24".into()
            } else {
                "Mono8".into()
            },
            max_fps: settings.video.fps,
            raw_line: String::new(),
        }
    }

    pub(super) fn open(
        settings: &StationSettings,
        options: &SessionOptions,
        mode: &CameraMode,
    ) -> Result<Self, SessionError> {
        let requested = options.camera_backend;
        let pacer = FramePacer::new(settings.video.fps);
        match requested {
            VideoBackend::Diagnostic => {
                let mut camera = SoftwareCamera::default();
                camera.open(mode);
                camera.start();
                Ok(Self::Diagnostic(camera))
            }
            VideoBackend::V4l2 => {
                let config = V4l2Config {
                    device: if settings.video.device.is_empty() {
                        format!("/dev/video{}", settings.video.local_camera_index)
                    } else {
                        settings.video.device.clone()
                    },
                    width: settings.video.width,
                    height: settings.video.height,
                    fps: settings.video.fps,
                    pixel_format: if settings.video.pixel_format.is_empty() {
                        if settings.video.bpp == 8 {
                            "GREY"
                        } else {
                            "RGB3"
                        }
                        .into()
                    } else {
                        settings.video.pixel_format.clone()
                    },
                };
                let explain =
                    |error| SessionError::VideoBackend(explain_v4l2_failure(&error, &config));
                let mut camera = V4l2Camera::open(config.clone()).map_err(explain)?;
                camera.start().map_err(explain)?;
                Ok(Self::V4l2(camera, pacer))
            }
            VideoBackend::MediaFoundation => MfConfig::from_settings(&settings.video)
                .and_then(MfCamera::open)
                .map(|camera| Self::MediaFoundation(camera, pacer))
                .map_err(|error| SessionError::VideoBackend(error.to_string())),
            VideoBackend::Ximea => {
                let config = XimeaConfig::from_mode(settings.video.local_camera_index, mode);
                let mut camera = open_ximea_strict(config)
                    .map_err(|error| SessionError::VideoBackend(error.to_string()))?;
                camera
                    .start()
                    .map_err(|error| SessionError::VideoBackend(error.to_string()))?;
                Ok(Self::Ximea(camera, pacer))
            }
        }
    }

    pub(super) fn name(&self) -> &'static str {
        match self {
            Self::Diagnostic(_) => "DiagnosticCamera (synthetic)",
            Self::Ximea(..) => "Ximea",
            Self::V4l2(..) => "V4L2",
            Self::MediaFoundation(..) => "Media Foundation",
        }
    }

    /// Grab one frame. A native camera that delivers faster than the configured
    /// rate has the frames above it dropped here, before they are prepared.
    pub(super) fn grab(&mut self) -> Result<(Vec<u8>, String), SessionError> {
        loop {
            let frame = self.grab_next()?;
            if self.pacer().is_none_or(|pacer| pacer.admit(Instant::now())) {
                return Ok(frame);
            }
        }
    }

    fn pacer(&mut self) -> Option<&mut FramePacer> {
        match self {
            Self::Diagnostic(_) => None,
            Self::Ximea(_, pacer) | Self::V4l2(_, pacer) | Self::MediaFoundation(_, pacer) => {
                Some(pacer)
            }
        }
    }

    /// The camera's next frame. Transient errors (late, truncated or undecodable frames) skip the
    /// frame; the grab fails after `MAX_CONSECUTIVE_GRAB_ERRORS` in a row or `MAX_GRAB_ERROR_RUN`. Fatal errors
    /// (device gone, cancelled) fail at once.
    fn grab_next(&mut self) -> Result<(Vec<u8>, String), SessionError> {
        let mut consecutive = 0;
        let mut first_error = None;
        loop {
            let (error, transient) = match self.grab_once() {
                Ok(frame) => return Ok(frame),
                Err(failure) => failure,
            };
            consecutive += 1;
            let run_started = *first_error.get_or_insert_with(Instant::now);
            if !transient
                || consecutive >= MAX_CONSECUTIVE_GRAB_ERRORS
                || run_started.elapsed() >= MAX_GRAB_ERROR_RUN
            {
                return Err(SessionError::VideoBackend(error));
            }
        }
    }

    /// One grab; the error text and whether the next grab may still succeed.
    fn grab_once(&mut self) -> Result<(Vec<u8>, String), (String, bool)> {
        match self {
            Self::Diagnostic(camera) => Ok(camera.grab()),
            Self::V4l2(camera, _) => camera
                .grab()
                .map_err(|error| (error.to_string(), error.is_transient())),
            Self::Ximea(camera, _) => camera
                .grab()
                .map(|frame| (frame.pixels, frame.pixel_format))
                .map_err(|error| (error.to_string(), error.is_transient())),
            Self::MediaFoundation(camera, _) => camera
                .grab()
                .map_err(|error| (error.to_string(), error.is_transient())),
        }
    }

    pub(super) fn cancellation_handle(&self) -> Option<CameraInterrupt> {
        match self {
            Self::V4l2(camera, _) => Some(CameraInterrupt::V4l2(camera.cancellation_handle())),
            Self::MediaFoundation(camera, _) => {
                Some(CameraInterrupt::MediaFoundation(camera.shutdown_handle()))
            }
            _ => None,
        }
    }

    /// The camera's own rate where it may differ from the requested one.
    pub(super) fn frame_rate(&self) -> Option<f64> {
        match self {
            Self::MediaFoundation(camera, _) => camera.frame_rate(),
            _ => None,
        }
    }

    pub(super) fn stop(&mut self) -> Result<(), SessionError> {
        match self {
            Self::Diagnostic(camera) => {
                camera.stop();
                Ok(())
            }
            Self::V4l2(camera, _) => camera
                .stop()
                .map_err(|error| SessionError::Cleanup(format!("video backend: {error}"))),
            Self::Ximea(camera, _) => camera
                .stop()
                .map_err(|error| SessionError::Cleanup(format!("video backend: {error}"))),
            Self::MediaFoundation(camera, _) => camera
                .stop()
                .map_err(|error| SessionError::Cleanup(format!("video backend: {error}"))),
        }
    }
}

pub(super) enum SessionAudioBackend {
    Inactive,
    Alsa {
        audio: AlsaAudio,
        capture: Vec<u8>,
        playout: Vec<u8>,
    },
    Diagnostic {
        audio: SoftwareAudio,
        capture: Vec<u8>,
    },
    PortAudio {
        audio: StrictPortAudio,
        capture: Vec<u8>,
        playout: Vec<u8>,
        /// Capture blocks discarded to keep the device queue shallow.
        capture_backlog_drops: u64,
        /// Capture waits that expired without a block (sent as silence-skip).
        capture_timeouts: u64,
    },
}

impl SessionAudioBackend {
    pub(super) fn open(
        settings: &StationSettings,
        options: &SessionOptions,
    ) -> Result<Self, SessionError> {
        if !options.stream_tx_audio && !options.stream_rx_audio {
            return Ok(Self::Inactive);
        }
        let requested = options.audio_backend;
        match requested {
            AudioBackend::Diagnostic => {
                let mut audio = SoftwareAudio::default();
                audio.open(
                    settings.audio.sample_rate,
                    settings.audio.channels,
                    settings.audio.bits_per_sample,
                    settings.audio.buffer_samples,
                );
                audio.start();
                Ok(Self::Diagnostic {
                    audio,
                    capture: Vec::new(),
                })
            }
            AudioBackend::Alsa => {
                let config = AlsaConfig {
                    capture_enabled: options.stream_tx_audio,
                    playback_enabled: options.stream_rx_audio,
                    capture_device: if settings.audio.input_device.is_empty() {
                        "hw:0".into()
                    } else {
                        settings.audio.input_device.clone()
                    },
                    playback_device: if settings.audio.output_device.is_empty() {
                        "hw:0".into()
                    } else {
                        settings.audio.output_device.clone()
                    },
                    sample_rate: settings.audio.sample_rate,
                    channels: settings.audio.channels,
                    bits_per_sample: settings.audio.bits_per_sample,
                    frames_per_buffer: settings.audio.buffer_samples,
                };
                let capacity = config.frames_per_buffer as usize
                    * config.channels as usize
                    * usize::from(config.bits_per_sample / 8);
                let mut audio = AlsaAudio::open(config.clone()).map_err(|error| {
                    SessionError::AudioBackend(explain_alsa_failure(&error, &config))
                })?;
                audio
                    .start()
                    .map_err(|error| SessionError::AudioBackend(error.to_string()))?;
                Ok(Self::Alsa {
                    audio,
                    capture: Vec::with_capacity(capacity),
                    playout: Vec::with_capacity(capacity),
                })
            }
            AudioBackend::PortAudioAsio => {
                let config = PortAudioConfig::from_settings(&settings.audio);
                let mut audio = open_portaudio_strict(config)
                    .map_err(|error| SessionError::AudioBackend(error.to_string()))?;
                audio
                    .start()
                    .map_err(|error| SessionError::AudioBackend(error.to_string()))?;
                Ok(Self::PortAudio {
                    audio,
                    capture: Vec::new(),
                    playout: Vec::new(),
                    capture_backlog_drops: 0,
                    capture_timeouts: 0,
                })
            }
        }
    }

    pub(super) fn name(&self) -> &'static str {
        match self {
            Self::Inactive => "",
            Self::Diagnostic { .. } => "DiagnosticAudio (synthetic)",
            Self::PortAudio { .. } => "PortAudio ASIO",
            Self::Alsa { .. } => "ALSA",
        }
    }

    pub(super) fn buffer_samples(&self) -> u32 {
        match self {
            Self::Inactive => 0,
            Self::Diagnostic { audio, .. } => audio.buffer_samples,
            Self::PortAudio { audio, .. } => audio.config().frames_per_buffer,
            Self::Alsa { audio, .. } => audio.config().frames_per_buffer,
        }
    }

    pub(super) fn read_pcm(&mut self) -> Result<&[u8], SessionError> {
        match self {
            Self::Inactive => Err(SessionError::Configuration(
                "audio streams are disabled".into(),
            )),
            Self::Diagnostic { audio, capture } => {
                audio.read_pcm_into(capture);
                Ok(capture)
            }
            Self::Alsa { audio, capture, .. } => {
                audio
                    .read_pcm_into(capture)
                    .map_err(|error| SessionError::AudioBackend(error.to_string()))?;
                Ok(capture)
            }
            Self::PortAudio {
                audio,
                capture,
                capture_backlog_drops,
                capture_timeouts,
                ..
            } => {
                *capture_backlog_drops += audio.trim_capture_backlog() as u64;
                let callback_period = f64::from(audio.config().frames_per_buffer)
                    / f64::from(audio.config().sample_rate.max(1));
                let timeout = Duration::from_secs_f64((callback_period * 4.0).clamp(0.002, 0.02));
                match audio.read_pcm_timeout_into(timeout, capture) {
                    Ok(()) => {}
                    // A missed capture block is a skipped send, not a failure.
                    Err(PortAudioError::CaptureUnavailable) => {
                        *capture_timeouts += 1;
                        capture.clear();
                    }
                    Err(error) => return Err(SessionError::AudioBackend(error.to_string())),
                }
                Ok(capture)
            }
        }
    }

    /// Queues one remote block for playout. Returns whether an older queued
    /// block had to be displaced to make room, which the caller reports as a
    /// drop instead of a session failure: the device keeps the newest audio.
    pub(super) fn play_pcm(&mut self, pcm: &[u8]) -> Result<bool, SessionError> {
        match self {
            Self::Inactive => Err(SessionError::Configuration(
                "audio streams are disabled".into(),
            )),
            Self::Diagnostic { .. } => Ok(false),
            Self::Alsa { audio, playout, .. } => {
                let config = audio.config();
                let frame_bytes =
                    usize::from(config.channels) * usize::from(config.bits_per_sample / 8);
                let block_bytes = frame_bytes * config.frames_per_buffer as usize;
                write_reblocked(playout, pcm, block_bytes, frame_bytes, |block| {
                    // `true`: the output stayed full and this block is lost.
                    audio
                        .write_pcm(block)
                        .map_err(|error| SessionError::AudioBackend(error.to_string()))
                })
            }
            Self::PortAudio { audio, playout, .. } => {
                let config = audio.config();
                let frame_bytes = config.channels as usize * (config.bits_per_sample as usize / 8);
                let block_bytes = frame_bytes * config.frames_per_buffer as usize;
                write_reblocked(playout, pcm, block_bytes, frame_bytes, |block| {
                    match audio.write_pcm(block) {
                        Ok(()) => Ok(false),
                        // The ring already replaced its oldest block with this
                        // one; the session continues with the freshest audio.
                        Err(PortAudioError::PlaybackQueueFull) => Ok(true),
                        Err(error) => Err(SessionError::AudioBackend(error.to_string())),
                    }
                })
            }
        }
    }

    pub(super) fn xruns(&self) -> Option<u64> {
        match self {
            Self::Alsa { audio, .. } => Some(audio.xruns()),
            Self::PortAudio { audio, .. } => {
                let stats = audio.callback_stats();
                Some(
                    stats.capture_overflow_blocks
                        + stats.playback_underflow_callbacks
                        + stats.portaudio_input_overflow_callbacks
                        + stats.portaudio_output_underflow_callbacks,
                )
            }
            _ => None,
        }
    }

    /// Complete capture blocks waiting in the device queue; `None` when the
    /// backend has no device-side queue to pace from.
    pub(super) fn capture_blocks_ready(&self) -> Option<usize> {
        match self {
            Self::PortAudio { audio, .. } => Some(audio.callback_stats().capture_queued_blocks),
            Self::Alsa { audio, .. } => audio.capture_blocks_ready(),
            _ => None,
        }
    }

    /// Drops what the device captured while the camera opened, so the stream
    /// does not start late by that much.
    pub(super) fn start_with_empty_capture(&mut self) -> Result<(), SessionError> {
        match self {
            Self::PortAudio { audio, .. } => {
                audio.discard_capture_backlog(0);
                Ok(())
            }
            Self::Alsa { audio, .. } => audio
                .discard_capture_backlog()
                .map_err(|error| SessionError::AudioBackend(error.to_string())),
            _ => Ok(()),
        }
    }

    /// Input and output latency the driver granted, in milliseconds.
    pub(super) fn latency_ms(&self) -> Option<(f64, f64)> {
        match self {
            Self::PortAudio { audio, .. } => audio.latency().map(|latency| {
                (
                    latency.input_seconds * 1_000.0,
                    latency.output_seconds * 1_000.0,
                )
            }),
            _ => None,
        }
    }

    pub(super) fn capture_backlog_drops(&self) -> u64 {
        match self {
            Self::PortAudio {
                capture_backlog_drops,
                ..
            } => *capture_backlog_drops,
            Self::Alsa { audio, .. } => audio.capture_backlog_drops(),
            _ => 0,
        }
    }

    pub(super) fn capture_timeouts(&self) -> u64 {
        match self {
            Self::PortAudio {
                capture_timeouts, ..
            } => *capture_timeouts,
            Self::Alsa { audio, .. } => audio.capture_timeouts(),
            _ => 0,
        }
    }

    pub(super) fn stop(&mut self) -> Result<(), SessionError> {
        match self {
            Self::Inactive => Ok(()),
            Self::Diagnostic { audio, .. } => {
                audio.stop();
                Ok(())
            }
            Self::Alsa { audio, .. } => audio
                .stop()
                .map_err(|error| SessionError::Cleanup(format!("audio backend: {error}"))),
            Self::PortAudio { audio, .. } => audio
                .stop()
                .map_err(|error| SessionError::Cleanup(format!("audio backend: {error}"))),
        }
    }
}

/// Re-blocks remote audio to the local device block before it reaches the
/// playout ring. LoLa negotiates sample rate, depth, and channels but not the
/// frames per packet, so a 32-frame peer feeding a 64-frame device (or the
/// reverse) must keep playing instead of failing the session. The staging
/// buffer never retains more than one incomplete device block.
fn write_reblocked(
    staging: &mut Vec<u8>,
    pcm: &[u8],
    block_bytes: usize,
    frame_bytes: usize,
    mut write: impl FnMut(&[u8]) -> Result<bool, SessionError>,
) -> Result<bool, SessionError> {
    if block_bytes == 0
        || frame_bytes == 0
        || pcm.is_empty()
        || !pcm.len().is_multiple_of(frame_bytes)
    {
        return Err(SessionError::Protocol(format!(
            "remote audio block of {} bytes is not a whole number of {frame_bytes}-byte frames",
            pcm.len()
        )));
    }
    if staging.is_empty() && pcm.len() == block_bytes {
        return write(pcm);
    }
    staging.extend_from_slice(pcm);
    let mut displaced = false;
    let mut offset = 0;
    while staging.len() - offset >= block_bytes {
        displaced |= write(&staging[offset..offset + block_bytes])?;
        offset += block_bytes;
    }
    staging.drain(..offset);
    Ok(displaced)
}

#[cfg(test)]
mod reblock_tests {
    use super::write_reblocked;

    #[test]
    fn exact_blocks_bypass_staging_and_partial_blocks_accumulate() {
        let mut staging = Vec::new();
        let mut written: Vec<Vec<u8>> = Vec::new();
        let block: Vec<u8> = (0..8).collect();
        write_reblocked(&mut staging, &block, 8, 2, |b| {
            written.push(b.to_vec());
            Ok(false)
        })
        .unwrap();
        assert_eq!(written, vec![block.clone()]);
        assert!(staging.is_empty());

        for half in [&block[..4], &block[4..]] {
            write_reblocked(&mut staging, half, 8, 2, |b| {
                written.push(b.to_vec());
                Ok(false)
            })
            .unwrap();
        }
        assert_eq!(written.len(), 2);
        assert_eq!(written[1], block);
        assert!(staging.is_empty());

        let double: Vec<u8> = (0..16).collect();
        write_reblocked(&mut staging, &double, 8, 2, |b| {
            written.push(b.to_vec());
            Ok(false)
        })
        .unwrap();
        assert_eq!(written.len(), 4);
        assert_eq!(written[3], double[8..]);
        assert!(staging.is_empty());

        write_reblocked(&mut staging, &double[..6], 8, 2, |_| Ok(false)).unwrap();
        assert_eq!(staging.len(), 6);
        assert!(write_reblocked(&mut staging, &double[..3], 8, 2, |_| Ok(false)).is_err());
        assert!(write_reblocked(&mut staging, &[], 8, 2, |_| Ok(false)).is_err());
    }
}
