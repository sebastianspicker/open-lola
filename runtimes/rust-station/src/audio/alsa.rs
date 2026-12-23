//! Native ALSA duplex PCM for Linux.
//!
//! The backend loads `libasound` from trusted system directories at runtime.
//! PCM streams use nonblocking interleaved I/O with finite waits.

#[cfg(any(target_os = "linux", test))]
use std::sync::atomic::{AtomicBool, Ordering};
#[cfg(any(target_os = "linux", test))]
use std::sync::Arc;
#[cfg(any(target_os = "linux", test))]
use std::time::{Duration, Instant};
use thiserror::Error;

#[cfg(any(target_os = "linux", test))]
mod inventory_budget;
mod policy;
#[cfg(any(target_os = "linux", test))]
mod transfer;
#[doc(hidden)]
pub use policy::{backlog_blocks_to_drop, ring_is_usable, ring_target_frames, WriteStall};
#[cfg(any(target_os = "linux", test))]
use transfer::drive_transfer;

#[cfg(any(target_os = "linux", test))]
const WAIT_SLICE_MS: i32 = 2;
#[cfg(any(target_os = "linux", test))]
const MAX_RECOVERIES: usize = 4;
#[cfg(any(target_os = "linux", test))]
const EAGAIN: i32 = 11;
#[cfg(any(target_os = "linux", test))]
const EINTR: i32 = 4;
#[cfg(any(target_os = "linux", test))]
const EPIPE: i32 = 32;
#[cfg(any(target_os = "linux", test))]
const ESTRPIPE: i32 = 86;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AlsaConfig {
    pub capture_device: String,
    pub playback_device: String,
    pub sample_rate: u32,
    pub channels: u16,
    pub bits_per_sample: u16,
    pub frames_per_buffer: u32,
    pub capture_enabled: bool,
    pub playback_enabled: bool,
}

impl Default for AlsaConfig {
    fn default() -> Self {
        Self {
            capture_device: "hw:0".into(),
            playback_device: "hw:0".into(),
            sample_rate: 44_100,
            channels: 2,
            bits_per_sample: 16,
            frames_per_buffer: 64,
            capture_enabled: true,
            playback_enabled: true,
        }
    }
}

impl AlsaConfig {
    fn validate(&self) -> AlsaResult<()> {
        if !self.capture_enabled && !self.playback_enabled {
            return Err(AlsaError::InvalidConfig(
                "at least one PCM direction must be enabled".into(),
            ));
        }
        if self.capture_enabled && self.capture_device.trim().is_empty() {
            return Err(AlsaError::InvalidConfig(
                "capture_device must not be empty when capture is enabled".into(),
            ));
        }
        if self.capture_enabled {
            validation::validate_hardware_device("capture_device", &self.capture_device)?;
        }
        if self.playback_enabled && self.playback_device.trim().is_empty() {
            return Err(AlsaError::InvalidConfig(
                "playback_device must not be empty when playback is enabled".into(),
            ));
        }
        if self.playback_enabled {
            validation::validate_hardware_device("playback_device", &self.playback_device)?;
        }
        if self.sample_rate == 0 || self.channels == 0 || self.frames_per_buffer == 0 {
            return Err(AlsaError::InvalidConfig(
                "sample_rate, channels, and frames_per_buffer must be positive".into(),
            ));
        }
        if !matches!(self.bits_per_sample, 8 | 16 | 24 | 32) {
            return Err(AlsaError::InvalidConfig(format!(
                "unsupported bits_per_sample {}; expected 8, 16, 24, or 32",
                self.bits_per_sample
            )));
        }
        self.block_bytes()?;
        Ok(())
    }

    fn frame_bytes(&self) -> AlsaResult<usize> {
        usize::from(self.channels)
            .checked_mul(usize::from(self.bits_per_sample / 8))
            .ok_or_else(|| AlsaError::InvalidConfig("PCM frame size overflows usize".into()))
    }

    fn block_bytes(&self) -> AlsaResult<usize> {
        self.frame_bytes()?
            .checked_mul(self.frames_per_buffer as usize)
            .ok_or_else(|| AlsaError::InvalidConfig("PCM block size overflows usize".into()))
    }

    #[cfg(any(target_os = "linux", test))]
    fn timeout(&self) -> Duration {
        let period = f64::from(self.frames_per_buffer) / f64::from(self.sample_rate.max(1));
        Duration::from_secs_f64((period * 4.0).clamp(0.004, 0.020))
    }
}

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize)]
pub struct AlsaDeviceInfo {
    pub name: String,
    pub description: Option<String>,
    pub supports_capture: bool,
    pub supports_playback: bool,
}

#[derive(Debug, Error)]
pub enum AlsaError {
    #[error("ALSA inventory limit exceeded")]
    InventoryLimit,
    #[error("invalid ALSA configuration: {0}")]
    InvalidConfig(String),
    #[error("ALSA is supported only on Linux")]
    Unsupported,
    #[error("could not load ALSA: {0}")]
    Library(String),
    #[error("ALSA {operation} failed ({code}): {detail}")]
    Native {
        operation: &'static str,
        code: i32,
        detail: String,
    },
    #[error("ALSA {field} negotiation mismatch: requested {requested}, selected {actual}")]
    NegotiationMismatch {
        field: &'static str,
        requested: u64,
        actual: u64,
    },
    #[error("ALSA stream is not started")]
    NotStarted,
    #[error("ALSA {0} direction is disabled")]
    DirectionDisabled(&'static str),
    #[error("PCM payload length {actual} does not match {expected} bytes")]
    InvalidPayload { expected: usize, actual: usize },
    #[error("ALSA {operation} timed out")]
    Timeout { operation: &'static str },
    #[error("ALSA transfer was cancelled")]
    Cancelled,
}

pub type AlsaResult<T> = Result<T, AlsaError>;

#[cfg(any(target_os = "linux", test))]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) struct NegotiatedPcm {
    pub(super) sample_rate: u32,
    pub(super) channels: u16,
    pub(super) bits_per_sample: u16,
    pub(super) frames_per_buffer: u32,
}

#[cfg(any(target_os = "linux", test))]
impl From<&AlsaConfig> for NegotiatedPcm {
    fn from(config: &AlsaConfig) -> Self {
        Self {
            sample_rate: config.sample_rate,
            channels: config.channels,
            bits_per_sample: config.bits_per_sample,
            frames_per_buffer: config.frames_per_buffer,
        }
    }
}

#[cfg(any(target_os = "linux", test))]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum StreamDirection {
    Capture,
    Playback,
}

#[cfg(any(target_os = "linux", test))]
pub(super) trait PcmBackend {
    fn negotiated(&self, direction: StreamDirection) -> Option<NegotiatedPcm>;
    fn start(&mut self) -> AlsaResult<()>;
    fn stop(&mut self) -> AlsaResult<()>;
    /// Empties the capture ring and starts capture again.
    #[cfg_attr(not(target_os = "linux"), allow(dead_code))]
    fn restart_capture(&mut self) -> AlsaResult<()>;
    /// Frames the driver can transfer now without waiting.
    fn available_frames(&self, direction: StreamDirection) -> Result<usize, i32>;
    fn read_frames(&mut self, destination: &mut [u8], frames: usize) -> Result<usize, i32>;
    fn write_frames(&mut self, source: &[u8], frames: usize) -> Result<usize, i32>;
    fn wait(&mut self, direction: StreamDirection, timeout_ms: i32) -> Result<bool, i32>;
    fn recover(&mut self, direction: StreamDirection, error: i32) -> Result<(), i32>;
    fn error_text(&self, error: i32) -> String;
}

#[cfg(any(target_os = "linux", test))]
struct AlsaDriver<B: PcmBackend> {
    config: AlsaConfig,
    backend: B,
    started: bool,
    xruns: u64,
    /// Capture blocks discarded to keep the ring shallow.
    capture_backlog_drops: u64,
    /// Capture reads that expired without a whole block.
    capture_timeouts: u64,
    write_stall: WriteStall,
    cancelled: Arc<AtomicBool>,
    /// Per-transfer wall-clock budget; a field so tests can make it generous.
    timeout: Duration,
}

#[cfg(any(target_os = "linux", test))]
impl<B: PcmBackend> AlsaDriver<B> {
    fn new(config: AlsaConfig, backend: B) -> AlsaResult<Self> {
        config.validate()?;
        let expected = NegotiatedPcm::from(&config);
        for (enabled, direction) in [
            (config.capture_enabled, StreamDirection::Capture),
            (config.playback_enabled, StreamDirection::Playback),
        ] {
            if enabled {
                let actual = backend.negotiated(direction).ok_or_else(|| {
                    AlsaError::InvalidConfig("enabled ALSA direction was not opened".into())
                })?;
                verify_negotiation(expected, actual)?;
            }
        }
        Ok(Self {
            timeout: config.timeout(),
            config,
            backend,
            started: false,
            xruns: 0,
            capture_backlog_drops: 0,
            capture_timeouts: 0,
            write_stall: WriteStall::default(),
            cancelled: Arc::new(AtomicBool::new(false)),
        })
    }

    fn start(&mut self) -> AlsaResult<()> {
        if self.started {
            return Ok(());
        }
        self.cancelled.store(false, Ordering::Release);
        self.backend.start()?;
        self.started = true;
        Ok(())
    }

    fn stop(&mut self) -> AlsaResult<()> {
        self.cancelled.store(true, Ordering::Release);
        if !self.started {
            return Ok(());
        }
        self.started = false;
        self.backend.stop()
    }

    /// Whole capture blocks waiting in the ring; `None` without capture.
    #[cfg_attr(not(target_os = "linux"), allow(dead_code))]
    fn capture_blocks_ready(&self) -> Option<usize> {
        (self.started && self.config.capture_enabled).then(|| {
            // An overrun reads as nothing ready; the next read recovers it.
            self.backend
                .available_frames(StreamDirection::Capture)
                .map_or(0, |frames| {
                    frames / self.config.frames_per_buffer.max(1) as usize
                })
        })
    }

    /// Starts the capture ring empty, after work that let it fill or overrun.
    #[cfg_attr(not(target_os = "linux"), allow(dead_code))]
    fn discard_capture_backlog(&mut self) -> AlsaResult<()> {
        if !self.started || !self.config.capture_enabled {
            return Ok(());
        }
        self.backend.restart_capture()
    }

    fn read_pcm_into(&mut self, output: &mut Vec<u8>) -> AlsaResult<()> {
        self.ensure_started()?;
        if !self.config.capture_enabled {
            return Err(AlsaError::DirectionDisabled("capture"));
        }
        let block_bytes = self.config.block_bytes()?;
        output.clear();
        output.resize(block_bytes, 0);
        let result = self
            .drop_capture_backlog(output)
            .and_then(|()| self.read_block(output));
        match result {
            Ok(()) => Ok(()),
            Err(AlsaError::Timeout { .. }) => {
                self.capture_timeouts = self.capture_timeouts.saturating_add(1);
                output.clear();
                Ok(())
            }
            Err(error) => {
                output.clear();
                Err(error)
            }
        }
    }

    /// Reads old blocks into `scratch` until one whole block is left.
    fn drop_capture_backlog(&mut self, scratch: &mut [u8]) -> AlsaResult<()> {
        let Ok(available) = self.backend.available_frames(StreamDirection::Capture) else {
            return Ok(());
        };
        let period = self.config.frames_per_buffer as usize;
        for _ in 0..backlog_blocks_to_drop(available, period) {
            self.read_block(scratch)?;
            self.capture_backlog_drops = self.capture_backlog_drops.saturating_add(1);
        }
        Ok(())
    }

    fn read_block(&mut self, output: &mut [u8]) -> AlsaResult<()> {
        let frame_bytes = self.config.frame_bytes()?;
        drive_transfer(
            &mut self.backend,
            &self.cancelled,
            &mut self.xruns,
            StreamDirection::Capture,
            self.config.frames_per_buffer as usize,
            Instant::now() + self.timeout,
            |backend, offset, remaining| {
                backend.read_frames(&mut output[offset * frame_bytes..], remaining)
            },
        )
    }

    /// Writes one block; whether it was dropped because the output stayed full.
    /// The unwritten rest of a dropped block is discarded, and transfers count
    /// whole frames, so the next block still starts on the first channel.
    fn write_pcm(&mut self, pcm: &[u8]) -> AlsaResult<bool> {
        self.ensure_started()?;
        if !self.config.playback_enabled {
            return Err(AlsaError::DirectionDisabled("playback"));
        }
        let expected = self.config.block_bytes()?;
        if pcm.len() != expected {
            return Err(AlsaError::InvalidPayload {
                expected,
                actual: pcm.len(),
            });
        }
        let frame_bytes = self.config.frame_bytes()?;
        let began = Instant::now();
        let mut written = 0;
        let result = drive_transfer(
            &mut self.backend,
            &self.cancelled,
            &mut self.xruns,
            StreamDirection::Playback,
            self.config.frames_per_buffer as usize,
            began + self.timeout,
            |backend, offset, remaining| {
                let transfer = backend.write_frames(&pcm[offset * frame_bytes..], remaining);
                written += transfer.unwrap_or(0);
                transfer
            },
        );
        let timed_out = matches!(result, Err(AlsaError::Timeout { .. }));
        let stalled = self
            .write_stall
            .is_fatal(written, timed_out, began, Instant::now());
        match result {
            Ok(()) => Ok(false),
            Err(AlsaError::Timeout { .. }) if !stalled => Ok(true),
            Err(error) => Err(error),
        }
    }

    fn ensure_started(&self) -> AlsaResult<()> {
        self.started.then_some(()).ok_or(AlsaError::NotStarted)
    }
}

#[cfg(any(target_os = "linux", test))]
impl StreamDirection {
    fn label(self) -> &'static str {
        match self {
            Self::Capture => "capture",
            Self::Playback => "playback",
        }
    }
}

#[cfg(any(target_os = "linux", test))]
fn verify_negotiation(expected: NegotiatedPcm, actual: NegotiatedPcm) -> AlsaResult<()> {
    let values = [
        (
            "sample_rate",
            u64::from(expected.sample_rate),
            u64::from(actual.sample_rate),
        ),
        (
            "channels",
            u64::from(expected.channels),
            u64::from(actual.channels),
        ),
        (
            "bits_per_sample",
            u64::from(expected.bits_per_sample),
            u64::from(actual.bits_per_sample),
        ),
        (
            "frames_per_buffer",
            u64::from(expected.frames_per_buffer),
            u64::from(actual.frames_per_buffer),
        ),
    ];
    for (field, requested, selected) in values {
        if requested != selected {
            return Err(AlsaError::NegotiationMismatch {
                field,
                requested,
                actual: selected,
            });
        }
    }
    Ok(())
}

pub struct AlsaAudio {
    #[cfg(target_os = "linux")]
    driver: AlsaDriver<native::NativeBackend>,
}

impl AlsaAudio {
    pub fn open(config: AlsaConfig) -> AlsaResult<Self> {
        config.validate()?;
        #[cfg(target_os = "linux")]
        {
            let backend = native::NativeBackend::open(&config)?;
            Ok(Self {
                driver: AlsaDriver::new(config, backend)?,
            })
        }
        #[cfg(not(target_os = "linux"))]
        {
            let _ = config;
            Err(AlsaError::Unsupported)
        }
    }

    pub fn start(&mut self) -> AlsaResult<()> {
        platform_call!(self, start)
    }
    pub fn read_pcm_into(&mut self, output: &mut Vec<u8>) -> AlsaResult<()> {
        #[cfg(target_os = "linux")]
        {
            self.driver.read_pcm_into(output)
        }
        #[cfg(not(target_os = "linux"))]
        {
            let _ = output;
            Err(AlsaError::Unsupported)
        }
    }
    /// Writes one block; `true` when it was dropped because the output stayed
    /// full for one transfer limit.
    pub fn write_pcm(&mut self, pcm: &[u8]) -> AlsaResult<bool> {
        #[cfg(target_os = "linux")]
        {
            self.driver.write_pcm(pcm)
        }
        #[cfg(not(target_os = "linux"))]
        {
            let _ = pcm;
            Err(AlsaError::Unsupported)
        }
    }
    pub fn stop(&mut self) -> AlsaResult<()> {
        platform_call!(self, stop)
    }
    pub fn discard_capture_backlog(&mut self) -> AlsaResult<()> {
        platform_call!(self, discard_capture_backlog)
    }
    pub fn capture_blocks_ready(&self) -> Option<usize> {
        #[cfg(target_os = "linux")]
        {
            self.driver.capture_blocks_ready()
        }
        #[cfg(not(target_os = "linux"))]
        {
            None
        }
    }
    pub fn capture_backlog_drops(&self) -> u64 {
        #[cfg(target_os = "linux")]
        {
            self.driver.capture_backlog_drops
        }
        #[cfg(not(target_os = "linux"))]
        {
            0
        }
    }
    pub fn capture_timeouts(&self) -> u64 {
        #[cfg(target_os = "linux")]
        {
            self.driver.capture_timeouts
        }
        #[cfg(not(target_os = "linux"))]
        {
            0
        }
    }
    pub fn config(&self) -> &AlsaConfig {
        #[cfg(target_os = "linux")]
        {
            &self.driver.config
        }
        #[cfg(not(target_os = "linux"))]
        {
            panic!("AlsaAudio cannot be constructed off Linux")
        }
    }
    pub fn xruns(&self) -> u64 {
        #[cfg(target_os = "linux")]
        {
            self.driver.xruns
        }
        #[cfg(not(target_os = "linux"))]
        {
            0
        }
    }
}

macro_rules! platform_call {
    ($self:ident, $method:ident) => {{
        #[cfg(target_os = "linux")]
        {
            $self.driver.$method()
        }
        #[cfg(not(target_os = "linux"))]
        {
            Err(AlsaError::Unsupported)
        }
    }};
}
use platform_call;

#[cfg(target_os = "linux")]
impl Drop for AlsaAudio {
    fn drop(&mut self) {
        let _ = self.driver.stop();
    }
}

pub fn inventory_alsa_devices() -> AlsaResult<Vec<AlsaDeviceInfo>> {
    #[cfg(target_os = "linux")]
    {
        native::inventory()
    }
    #[cfg(not(target_os = "linux"))]
    {
        Err(AlsaError::Unsupported)
    }
}

#[cfg(target_os = "linux")]
mod native;
#[cfg(test)]
mod tests;
mod validation;
