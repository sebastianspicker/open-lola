//! Isolated camera capture and image preparation.
//!
//! Native camera handles are created, used, and stopped on this worker. The
//! scheduler only observes completed frames through a depth-one mailbox.

use super::backends::{CameraInterrupt, SessionCameraBackend};
use super::types::session_cancelled;
use super::video::{prepare_video_capture, PreparedCapture};
use super::SessionOptions;
use crate::config::{CameraMode, ColorSettings, StationSettings, VideoBackend};
use crate::station::sync::lock_unpoison;
use crate::station::SessionError;
use crate::video::BayerPattern;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

/// Admits native camera frames at the configured rate by the time they arrive,
/// without waiting: a waiting worker would leave the driver queue full.
#[doc(hidden)]
#[derive(Debug)]
pub struct FramePacer {
    period: Duration,
    next: Option<Instant>,
}

impl FramePacer {
    pub fn new(fps: u32) -> Self {
        Self {
            period: frame_period(fps),
            next: None,
        }
    }

    /// Whether the frame that arrived at `at` is used. A quarter period of
    /// slack keeps camera jitter from costing frames at the nominal rate.
    pub fn admit(&mut self, at: Instant) -> bool {
        let slack = self.period / 4;
        if self.next.is_some_and(|next| at + slack < next) {
            return false;
        }
        // The schedule advances by whole periods; a late frame restarts it.
        self.next = Some(
            self.next
                .map_or(at + self.period, |next| (next + self.period).max(at)),
        );
        true
    }
}

/// Only pictures made here need the worker to wait between frames; a native
/// camera paces itself in `grab`.
#[doc(hidden)]
pub fn paced_by_clock(options: &SessionOptions) -> bool {
    options.test_signal_send() || options.camera_backend == VideoBackend::Diagnostic
}

fn frame_period(fps: u32) -> Duration {
    Duration::from_secs_f64(1.0 / f64::from(fps.max(1)))
}

/// A running camera that delivers nothing for this long has failed.
const CAMERA_STALL_LIMIT: Duration = Duration::from_secs(3);

/// Time since the camera last delivered. It watches from outside the capture
/// thread, which a silent camera can block for good.
#[doc(hidden)]
#[derive(Debug, Clone, Copy)]
pub struct StallClock {
    last: Instant,
}

impl StallClock {
    pub fn new(now: Instant) -> Self {
        Self { last: now }
    }

    pub fn delivered(&mut self, at: Instant) {
        self.last = at;
    }

    pub fn stalled(&self, now: Instant) -> bool {
        now.saturating_duration_since(self.last) >= CAMERA_STALL_LIMIT
    }
}

struct Newest {
    capture: Option<Result<PreparedCapture, SessionError>>,
    clock: StallClock,
}

#[derive(Clone)]
pub(super) struct CaptureMailbox {
    newest: Arc<Mutex<Newest>>,
}

impl CaptureMailbox {
    fn new() -> Self {
        Self {
            newest: Arc::new(Mutex::new(Newest {
                capture: None,
                clock: StallClock::new(Instant::now()),
            })),
        }
    }

    fn publish(&self, capture: Result<PreparedCapture, SessionError>) -> bool {
        let mut newest = lock_unpoison(&self.newest);
        newest.clock.delivered(Instant::now());
        newest.capture.replace(capture).is_some()
    }

    pub(super) fn take(&self) -> Option<Result<PreparedCapture, SessionError>> {
        let mut newest = lock_unpoison(&self.newest);
        if let Some(capture) = newest.capture.take() {
            return Some(capture);
        }
        newest.clock.stalled(Instant::now()).then(|| {
            Err(SessionError::VideoBackend(format!(
                "camera delivered no frame for {} s",
                CAMERA_STALL_LIMIT.as_secs()
            )))
        })
    }
}

pub(super) struct CaptureWorker {
    mailbox: CaptureMailbox,
    stopped: Arc<AtomicBool>,
    handle: Option<JoinHandle<Result<(), SessionError>>>,
    ready: CameraReady,
    cancellation: Arc<Mutex<Option<CameraInterrupt>>>,
}

/// What the capture thread reports once its camera is open.
#[derive(Clone)]
struct CameraReady {
    name: String,
    frame_rate: Option<f64>,
}

struct CaptureJob {
    settings: StationSettings,
    options: SessionOptions,
    mode: CameraMode,
    packet_size: usize,
    stream_w: u32,
    stream_h: u32,
    colors: Option<ColorSettings>,
    bayer: BayerPattern,
    jpeg: bool,
}

impl CaptureJob {
    fn cancelled(&self, stopped: &AtomicBool) -> bool {
        stopped.load(Ordering::Acquire) || session_cancelled(&self.options)
    }

    fn prepare(
        &self,
        camera: &mut SessionCameraBackend,
        frame_index: u32,
    ) -> Result<PreparedCapture, SessionError> {
        prepare_video_capture(
            camera,
            self.packet_size,
            self.stream_w,
            self.stream_h,
            self.settings.video.width,
            self.settings.video.height,
            self.settings.video.jpeg_quality,
            self.settings.video.bayer,
            &self.options,
            self.colors.as_ref(),
            self.bayer,
            self.jpeg,
            frame_index,
        )
    }

    fn capture_period(&self) -> Duration {
        frame_period(self.settings.video.fps)
    }
}

impl CaptureWorker {
    #[allow(clippy::too_many_arguments)]
    pub(super) fn start(
        settings: &StationSettings,
        options: &SessionOptions,
        mode: CameraMode,
        packet_size: usize,
        stream_w: u32,
        stream_h: u32,
        colors: Option<ColorSettings>,
        bayer: BayerPattern,
        jpeg: bool,
    ) -> Result<Self, SessionError> {
        if session_cancelled(options) {
            return Err(SessionError::PeerDisconnect(
                "session cancelled before camera worker open".into(),
            ));
        }
        let job = CaptureJob {
            settings: settings.clone(),
            options: options.clone(),
            mode,
            packet_size,
            stream_w,
            stream_h,
            colors,
            bayer,
            jpeg,
        };
        let mailbox = CaptureMailbox::new();
        let worker_mailbox = mailbox.clone();
        let stopped = Arc::new(AtomicBool::new(false));
        let worker_stopped = Arc::clone(&stopped);
        let cancellation = Arc::new(Mutex::new(None));
        let worker_cancellation = Arc::clone(&cancellation);
        let (ready_tx, ready_rx) = mpsc::sync_channel(1);
        let handle = thread::Builder::new()
            .name("rusty-lola-capture".into())
            .spawn(move || {
                run_capture_worker(
                    job,
                    worker_mailbox,
                    worker_stopped,
                    worker_cancellation,
                    ready_tx,
                )
            })
            .map_err(|error| {
                SessionError::VideoBackend(format!("start capture worker: {error}"))
            })?;
        let ready = match await_ready(ready_rx, options, &stopped) {
            Ok(ready) => ready,
            Err(primary) => {
                stopped.store(true, Ordering::Release);
                let _ = join_bounded(handle);
                return Err(primary);
            }
        };
        // Opening the camera is not a stall.
        lock_unpoison(&mailbox.newest)
            .clock
            .delivered(Instant::now());
        Ok(Self {
            mailbox,
            stopped,
            handle: Some(handle),
            ready,
            cancellation,
        })
    }

    pub(super) fn name(&self) -> &str {
        &self.ready.name
    }

    pub(super) fn frame_rate(&self) -> Option<f64> {
        self.ready.frame_rate
    }

    pub(super) fn take(&self) -> Option<Result<PreparedCapture, SessionError>> {
        self.mailbox.take()
    }

    pub(super) fn stop(&mut self) -> Result<(), SessionError> {
        self.stopped.store(true, Ordering::Release);
        if let Some(camera) = lock_unpoison(&self.cancellation).as_ref() {
            camera.interrupt();
        }
        let Some(handle) = self.handle.take() else {
            return Ok(());
        };
        join_bounded(handle)
    }
}

/// A native grab can block forever even after its interrupt, so shutdown waits a
/// bounded time and then detaches the thread instead of hanging the session teardown.
fn join_bounded(handle: JoinHandle<Result<(), SessionError>>) -> Result<(), SessionError> {
    const STOP_TIMEOUT: Duration = Duration::from_secs(2);
    let deadline = Instant::now() + STOP_TIMEOUT;
    while !handle.is_finished() {
        if Instant::now() >= deadline {
            return Err(SessionError::Cleanup(format!(
                "capture worker did not stop within {} s and was detached",
                STOP_TIMEOUT.as_secs()
            )));
        }
        thread::sleep(Duration::from_millis(5));
    }
    handle
        .join()
        .map_err(|_| SessionError::Cleanup("capture worker panicked".into()))?
}

fn run_capture_worker(
    job: CaptureJob,
    mailbox: CaptureMailbox,
    stopped: Arc<AtomicBool>,
    cancellation: Arc<Mutex<Option<CameraInterrupt>>>,
    ready: mpsc::SyncSender<Result<CameraReady, SessionError>>,
) -> Result<(), SessionError> {
    if job.cancelled(&stopped) {
        return notify_worker_error(
            &ready,
            SessionError::PeerDisconnect("session cancelled before camera backend open".into()),
        );
    }
    let mut camera = match SessionCameraBackend::open(&job.settings, &job.options, &job.mode) {
        Ok(camera) => camera,
        Err(error) => return notify_worker_error(&ready, error),
    };
    *lock_unpoison(&cancellation) = camera.cancellation_handle();
    if job.cancelled(&stopped) {
        return stop_cancelled_camera(&ready, &mut camera);
    }
    let opened = CameraReady {
        name: camera.name().to_string(),
        frame_rate: camera.frame_rate(),
    };
    if ready.send(Ok(opened)).is_err() {
        return camera.stop();
    }
    run_capture_loop(&job, &mailbox, &stopped, &mut camera).and(camera.stop())
}

fn notify_worker_error(
    ready: &mpsc::SyncSender<Result<CameraReady, SessionError>>,
    error: SessionError,
) -> Result<(), SessionError> {
    let _ = ready.send(Err(error.clone()));
    Err(error)
}

fn stop_cancelled_camera(
    ready: &mpsc::SyncSender<Result<CameraReady, SessionError>>,
    camera: &mut SessionCameraBackend,
) -> Result<(), SessionError> {
    let error = SessionError::PeerDisconnect("session cancelled after camera backend open".into());
    let _ = ready.send(Err(error.clone()));
    camera.stop().and(Err(error))
}

fn run_capture_loop(
    job: &CaptureJob,
    mailbox: &CaptureMailbox,
    stopped: &AtomicBool,
    camera: &mut SessionCameraBackend,
) -> Result<(), SessionError> {
    let mut frame_index = 0u32;
    let mut next_capture = Instant::now();
    loop {
        if job.cancelled(stopped) {
            return Ok(());
        }
        let prepared = job.prepare(camera, frame_index);
        frame_index = frame_index.wrapping_add(1);
        match prepared {
            Ok(prepared) => mailbox.publish(Ok(prepared)),
            Err(_) if job.cancelled(stopped) => return Ok(()),
            Err(error) => {
                mailbox.publish(Err(error.clone()));
                return Err(error);
            }
        };
        if paced_by_clock(&job.options) {
            next_capture += job.capture_period();
            wait_for_capture_deadline(&mut next_capture, job, stopped);
        }
    }
}

fn wait_for_capture_deadline(next_capture: &mut Instant, job: &CaptureJob, stopped: &AtomicBool) {
    let now = Instant::now();
    if *next_capture <= now {
        *next_capture = now;
        return;
    }
    while Instant::now() < *next_capture && !job.cancelled(stopped) {
        thread::sleep(
            next_capture
                .saturating_duration_since(Instant::now())
                .min(Duration::from_millis(5)),
        );
    }
}

impl Drop for CaptureWorker {
    fn drop(&mut self) {
        let _ = self.stop();
    }
}

fn await_ready(
    ready: Receiver<Result<CameraReady, SessionError>>,
    options: &SessionOptions,
    stopped: &AtomicBool,
) -> Result<CameraReady, SessionError> {
    loop {
        match ready.recv_timeout(Duration::from_millis(10)) {
            Ok(result) => return result,
            Err(mpsc::RecvTimeoutError::Timeout) if session_cancelled(options) => {
                stopped.store(true, Ordering::Release);
                return Err(SessionError::PeerDisconnect(
                    "session cancelled while camera backend opened".into(),
                ));
            }
            Err(mpsc::RecvTimeoutError::Timeout) => continue,
            Err(mpsc::RecvTimeoutError::Disconnected) => {
                return Err(SessionError::VideoBackend(
                    "capture worker stopped before backend readiness".into(),
                ));
            }
        }
    }
}
