use super::asio::require_asio_device_locked;
use super::callback::*;
use super::com::StreamThreadCom;
use super::devices::*;
use super::ffi::*;
use super::policy::{
    capture_backlog_limit, ring_blocks_for_latency, suggested_latency_seconds, CaptureBacklogLimit,
};
use super::*;
use std::time::{Duration, Instant};
/// `yield_now` attempts before a capture wait starts sleeping between polls.
const CAPTURE_YIELD_ATTEMPTS: u32 = 64;
/// Sleep between capture polls once the yield attempts are exhausted.
const CAPTURE_WAIT_SLEEP: Duration = Duration::from_micros(100);

/// Strict native duplex stream. It never invokes `SoftwareAudio`; every native
/// lifecycle and I/O failure is returned to the caller.
pub struct StrictPortAudio {
    stream: PaStreamHandle,
    config: PortAudioConfig,
    latency: Option<PortAudioLatency>,
    backlog_limit: CaptureBacklogLimit,
    /// Declared after the stream, so the stream closes while COM is alive.
    _com: StreamThreadCom,
}

/// The latency the driver granted, from `Pa_GetStreamInfo`.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PortAudioLatency {
    pub input_seconds: f64,
    pub output_seconds: f64,
}

impl StrictPortAudio {
    pub fn open(config: PortAudioConfig) -> PortAudioResult<Self> {
        config.validate()?;
        let callback = CallbackState::new(&config)?;
        let com = StreamThreadCom::enter().map_err(|detail| PortAudioError::Native {
            operation: "CoInitializeEx",
            detail,
        })?;
        let _guard = pa_lock();
        // A connect attempt tries again what failed before.
        retry_pa_locked();
        ensure_pa_ready_locked().map_err(|detail| PortAudioError::Native {
            operation: "Pa_Initialize",
            detail,
        })?;
        let (stream, latency) = with_pa_fns_locked(|fns| {
            let stream = open_duplex_stream_locked(fns, &config, callback)?;
            fns.lifecycle.stream_opened();
            let latency = stream_latency_locked(fns, stream.stream);
            Ok::<_, PortAudioError>((stream, latency))
        })
        .map_err(|detail| PortAudioError::Native {
            operation: "Pa_OpenStream",
            detail,
        })??;
        let PortAudioTransferMode::Callback { ring_blocks } = config.transfer_mode;
        let blocks = |seconds| {
            ring_blocks_for_latency(
                seconds,
                config.frames_per_buffer,
                config.sample_rate,
                ring_blocks,
            )
        };
        // The stream is not started yet, so no callback uses the rings.
        stream
            .callback
            .capture
            .set_capacity_before_use(blocks(latency.map(|latency| latency.input_seconds)));
        stream
            .callback
            .playback
            .set_capacity_before_use(blocks(latency.map(|latency| latency.output_seconds)));
        let backlog_limit = capture_backlog_limit(
            latency.map(|latency| latency.input_seconds),
            config.frames_per_buffer,
            config.sample_rate,
        );
        Ok(Self {
            stream,
            config,
            latency,
            backlog_limit,
            _com: com,
        })
    }

    pub fn latency(&self) -> Option<PortAudioLatency> {
        self.latency
    }

    pub fn config(&self) -> &PortAudioConfig {
        &self.config
    }

    pub fn callback_stats(&self) -> PortAudioCallbackStats {
        self.stream.callback.stats()
    }

    pub fn start(&mut self) -> PortAudioResult<()> {
        if self.stream.started {
            return Ok(());
        }
        let _guard = pa_lock();
        let stream = self.stream.stream;
        self.stream.callback.resume();
        let result = with_pa_fns_locked(|fns| {
            // SAFETY: the surrounding PortAudio ownership and pointer checks establish the operation preconditions.
            let code = unsafe { (fns.start_stream)(stream) };
            if code < PA_NO_ERROR {
                Err(PortAudioError::Native {
                    operation: "Pa_StartStream",
                    detail: error_text_fns(fns, code),
                })
            } else {
                Ok(())
            }
        })
        .map_err(|detail| PortAudioError::Native {
            operation: "Pa_StartStream",
            detail,
        })?;
        if let Err(error) = result {
            // Pa_StartStream can fail after Pa_OpenStream has allocated native
            // resources. Release the callback lock before rolling that stream
            // back through the same RAII close path.
            drop(_guard);
            let _ = self.stream.close_checked();
            return Err(error);
        }
        self.stream.started = true;
        Ok(())
    }

    /// Reads one capture block into caller-owned storage. After the first
    /// successful call at a fixed configuration, callback mode performs no
    /// capture-buffer allocation on the session thread.
    pub fn read_pcm_into(&mut self, pcm: &mut Vec<u8>) -> PortAudioResult<()> {
        if !self.stream.started {
            return Err(PortAudioError::NotStarted);
        }
        pcm.resize(self.expected_pcm_bytes(), 0);
        if !self.stream.callback.capture.pop_into(pcm)? {
            return Err(PortAudioError::CaptureUnavailable);
        }
        Ok(())
    }

    /// Waits for one complete callback capture block until `timeout` expires.
    /// Waiting stays on the session thread; the PortAudio callback remains
    /// lock-free and bounded.
    pub fn read_pcm_timeout_into(
        &mut self,
        timeout: Duration,
        pcm: &mut Vec<u8>,
    ) -> PortAudioResult<()> {
        let deadline = Instant::now() + timeout;
        let mut attempts = 0u32;
        loop {
            match self.read_pcm_into(pcm) {
                Err(PortAudioError::CaptureUnavailable) if Instant::now() < deadline => {
                    // Yield briefly for the common near-ready case, then sleep
                    // so a stalled device does not pin a core.
                    if attempts < CAPTURE_YIELD_ATTEMPTS {
                        attempts += 1;
                        std::thread::yield_now();
                    } else {
                        std::thread::sleep(CAPTURE_WAIT_SLEEP);
                    }
                }
                result => return result,
            }
        }
    }

    /// Drops capture that waits beyond what the driver delivers at once and
    /// returns how many blocks that were.
    pub fn trim_capture_backlog(&self) -> usize {
        let CaptureBacklogLimit { above, keep } = self.backlog_limit;
        if self.stream.callback.capture.queued_blocks() > above {
            self.discard_capture_backlog(keep)
        } else {
            0
        }
    }

    /// Drops the oldest queued capture blocks until at most `keep` remain and
    /// returns how many were dropped.
    pub fn discard_capture_backlog(&self, keep: usize) -> usize {
        let callback = &self.stream.callback;
        let mut dropped = 0;
        while callback.capture.queued_blocks() > keep && callback.capture.discard_oldest() {
            dropped += 1;
        }
        dropped
    }

    pub fn write_pcm(&mut self, pcm: &[u8]) -> PortAudioResult<()> {
        if !self.stream.started {
            return Err(PortAudioError::NotStarted);
        }
        let expected = self.config.frames_per_buffer as usize * self.bytes_per_frame();
        if pcm.len() != expected {
            return Err(PortAudioError::InvalidPayload {
                expected,
                actual: pcm.len(),
            });
        }
        if self.stream.callback.playback.push_from_ptr(pcm.as_ptr()) {
            return Err(PortAudioError::PlaybackQueueFull);
        }
        Ok(())
    }

    pub fn stop(&mut self) -> PortAudioResult<()> {
        self.stream.stop_checked()
    }

    pub(super) fn bytes_per_frame(&self) -> usize {
        self.config.channels as usize * (self.config.bits_per_sample as usize / 8)
    }

    pub(super) fn expected_pcm_bytes(&self) -> usize {
        self.config.frames_per_buffer as usize * self.bytes_per_frame()
    }
}

/// Open the strict native path. This is the session-integration entry point.
pub fn open_portaudio_strict(config: PortAudioConfig) -> PortAudioResult<StrictPortAudio> {
    StrictPortAudio::open(config)
}

pub(super) fn open_duplex_stream_locked(
    fns: &PaFns,
    config: &PortAudioConfig,
    callback: Arc<CallbackState>,
) -> PortAudioResult<PaStreamHandle> {
    let input_device = select_device_locked(fns, &config.input_device, true)?;
    let output_device = select_device_locked(fns, &config.output_device, false)?;
    require_asio_device_locked(fns, input_device, "input")?;
    require_asio_device_locked(fns, output_device, "output")?;
    let sample_format = config.sample_format()?;
    let channels = i32::from(config.channels);
    let input = PaStreamParameters {
        device: input_device,
        channel_count: config.input_channels()?,
        sample_format,
        suggested_latency: suggested_latency_seconds(config.frames_per_buffer, config.sample_rate),
        host_api_specific_stream_info: std::ptr::null_mut(),
    };
    let output = PaStreamParameters {
        device: output_device,
        channel_count: channels,
        sample_format,
        suggested_latency: input.suggested_latency,
        host_api_specific_stream_info: std::ptr::null_mut(),
    };
    let callback_function = {
        let callback: PaStreamCallback = portaudio_callback;
        callback as *const () as *mut std::ffi::c_void
    };
    let user_data = Arc::as_ptr(&callback) as *mut std::ffi::c_void;
    let frames_per_buffer = config.native_frames_per_buffer();
    let mut stream = std::ptr::null_mut();
    // SAFETY: the surrounding PortAudio ownership and pointer checks establish the operation preconditions.
    let code = unsafe {
        (fns.open_stream)(
            &mut stream,
            &input,
            &output,
            f64::from(config.sample_rate),
            frames_per_buffer,
            PA_NO_FLAG,
            callback_function,
            user_data,
        )
    };
    if code < PA_NO_ERROR || stream.is_null() {
        return Err(PortAudioError::Native {
            operation: "Pa_OpenStream",
            detail: error_text_fns(fns, code),
        });
    }
    Ok(PaStreamHandle {
        stream,
        started: false,
        callback,
    })
}

/// Granted latency of an open stream; `None` when this PortAudio cannot tell.
fn stream_latency_locked(fns: &PaFns, stream: *mut std::ffi::c_void) -> Option<PortAudioLatency> {
    let get_stream_info = fns.get_stream_info?;
    // SAFETY: `stream` is the handle Pa_OpenStream just returned, not yet
    // closed, and `pa_lock` is held.
    let info = unsafe { get_stream_info(stream) };
    if info.is_null() {
        return None;
    }
    // SAFETY: a non-null result points to the stream's own `PaStreamInfo`,
    // valid until the stream closes; its values are copied out here.
    let info = unsafe { &*info };
    Some(PortAudioLatency {
        input_seconds: info.input_latency,
        output_seconds: info.output_latency,
    })
}
