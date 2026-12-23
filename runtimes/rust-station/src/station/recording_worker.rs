//! Bounded session recording adapter; disk and codec work runs off the scheduler.
use super::dual_recorder::{DualRecordFinalize, DualRecordResult, DualStreamRecorder};
use super::SessionOptions;
use crate::config::StationSettings;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::mpsc::{self, SyncSender};
use std::sync::{
    atomic::{AtomicBool, AtomicUsize, Ordering},
    Arc, Mutex, OnceLock,
};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

mod audio;
mod finalize;
mod preview;
mod status;
mod video;
use audio::AudioJob;
pub(crate) use status::recording_trouble;
use status::SharedStatus;
pub use status::{RecordingCounters, RecordingStatus};
use video::{VideoJob, VideoPayload};

/// Sessions with a live recording worker.
static ACTIVE_SESSIONS: AtomicUsize = AtomicUsize::new(0);
/// Shared by one session's workers and released when the last of them ends.
struct WorkerLease;
impl Drop for WorkerLease {
    fn drop(&mut self) {
        ACTIVE_SESSIONS.fetch_sub(1, Ordering::AcqRel);
    }
}
struct QueueSlot(Arc<AtomicUsize>);
impl Drop for QueueSlot {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::AcqRel);
    }
}

const QUEUE_CAPACITY: usize = 8;
/// The audio queue holds this much of every recorded side.
const AUDIO_QUEUE_SECONDS: u64 = 5;
/// Block size assumed when the caller names none (the LoLa default).
const DEFAULT_BLOCK_SAMPLES: u32 = 64;
const MAX_VIDEO_BYTES: usize = 16 * 1024 * 1024;
/// Finalization waits this long plus one second per queued video job.
const FINALIZE_BASE: Duration = Duration::from_secs(10);
/// Longest a finalize can wait.
pub const FINALIZE_BOUND: Duration =
    Duration::from_secs(FINALIZE_BASE.as_secs() + QUEUE_CAPACITY as u64);

fn audio_queue_capacity(sample_rate: u32, block_samples: u32, sides: u64) -> usize {
    (u64::from(sample_rate) * AUDIO_QUEUE_SECONDS * sides / u64::from(block_samples.max(1)))
        .clamp(256, 32_768) as usize
}

struct RecorderSpec {
    sample_rate: u32,
    channels: u16,
    bits_per_sample: u16,
    block_samples: u32,
    stem: String,
    local_audio: bool,
    remote_audio: bool,
    local_video: bool,
    remote_video: bool,
    format: String,
}

/// The session's record directory, created once by whichever worker needs it first.
struct SessionDirectory {
    root: Option<PathBuf>,
    created: OnceLock<Result<PathBuf, String>>,
}

#[derive(Clone)]
struct WorkerShared {
    _lease: Arc<WorkerLease>,
    spec: Arc<RecorderSpec>,
    directory: Arc<SessionDirectory>,
    cancelled: Arc<AtomicBool>,
    status: Arc<SharedStatus>,
    /// Output paths the workers opened, kept for a finalize that times out.
    known_paths: Arc<Mutex<DualRecordResult>>,
}

impl WorkerShared {
    fn open_recorder(&self, mode: &str) -> (Option<DualStreamRecorder>, DualRecordFinalize) {
        let none = DualRecordFinalize::default;
        let Some(root) = self.directory.root.as_deref() else {
            return (None, none());
        };
        let created = self
            .directory
            .created
            .get_or_init(|| session_directory(root, "recording"));
        let spec = &self.spec;
        match created {
            Ok(directory) => (
                Some(DualStreamRecorder::with_options(
                    directory,
                    spec.sample_rate,
                    spec.channels,
                    spec.bits_per_sample,
                    &spec.stem,
                    mode,
                    spec.local_audio,
                    spec.remote_audio,
                    spec.local_video,
                    spec.remote_video,
                    &spec.format,
                )),
                none(),
            ),
            Err(warning) => (
                None,
                DualRecordFinalize {
                    warnings: vec![warning.clone()],
                    ..none()
                },
            ),
        }
    }
}

#[derive(Clone, Copy, Default)]
struct RecordAdmission {
    local_audio: bool,
    remote_audio: bool,
    local_video: bool,
    remote_video: bool,
    previews: bool,
}

type Worker = JoinHandle<DualRecordFinalize>;

pub struct SessionRecorder {
    audio_sender: Option<SyncSender<AudioJob>>,
    video_sender: Option<SyncSender<VideoJob>>,
    audio_worker: Option<Worker>,
    video_worker: Option<Worker>,
    startup_error: Option<String>,
    /// Queued video jobs.
    pending: Arc<AtomicUsize>,
    cancelled: Arc<AtomicBool>,
    admission: RecordAdmission,
    /// Whether anything is to be recorded, as opposed to previews only.
    recording: bool,
    status: Arc<SharedStatus>,
    /// Zero of the frame index times.
    clock: Instant,
    known_paths: Arc<Mutex<DualRecordResult>>,
}
impl SessionRecorder {
    /// Recorder for a session's record and preview options, or `None` when neither is set.
    pub(crate) fn for_session(
        settings: &StationSettings,
        options: &SessionOptions,
    ) -> Option<Self> {
        let record_dir = options.record.then(|| options.record_dir.clone()).flatten();
        let preview_dir = options.preview_dir.clone();
        if record_dir.is_none() && preview_dir.is_none() {
            return None;
        }
        let mode = if options.record {
            settings.recording.mode.as_str()
        } else {
            "none"
        };
        let spec = RecorderSpec {
            sample_rate: settings.audio.sample_rate,
            channels: settings.audio.channels,
            bits_per_sample: settings.audio.bits_per_sample,
            block_samples: settings.audio.buffer_samples,
            stem: "session".into(),
            local_audio: options.record && settings.recording.record_local_audio,
            remote_audio: options.record && settings.recording.record_remote_audio,
            local_video: options.record && settings.recording.record_local_video,
            remote_video: options.record && settings.recording.record_remote_video,
            format: settings.recording.video_format.clone(),
        };
        Some(Self::open(record_dir, preview_dir, mode, spec))
    }

    #[allow(clippy::too_many_arguments)]
    pub fn with_options(
        record_root: Option<PathBuf>,
        preview_root: Option<PathBuf>,
        sample_rate: u32,
        channels: u16,
        bits_per_sample: u16,
        stem: &str,
        mode: &str,
        local_audio: bool,
        remote_audio: bool,
        local_video: bool,
        remote_video: bool,
        format: &str,
    ) -> Self {
        let spec = RecorderSpec {
            sample_rate,
            channels,
            bits_per_sample,
            block_samples: DEFAULT_BLOCK_SAMPLES,
            stem: stem.to_owned(),
            local_audio,
            remote_audio,
            local_video,
            remote_video,
            format: format.to_owned(),
        };
        Self::open(record_root, preview_root, mode, spec)
    }

    fn open(
        record_root: Option<PathBuf>,
        preview_root: Option<PathBuf>,
        mode: &str,
        mut spec: RecorderSpec,
    ) -> Self {
        // Normalised once here, matching the settings validator, for every consumer below.
        let mode = mode.trim().to_ascii_lowercase();
        spec.format = spec.format.trim().to_ascii_lowercase();
        let recording = record_root.is_some();
        let admission = RecordAdmission::new(
            &mode,
            recording && spec.local_audio,
            recording && spec.remote_audio,
            recording && spec.local_video,
            recording && spec.remote_video,
            preview_root.is_some(),
        );
        let mut recorder = Self::idle(admission);
        recorder.recording = recording;
        // `fetch_update` is deprecated in favour of `try_update` on recent
        // toolchains; the older name keeps the crate building on older stable.
        #[allow(deprecated)]
        let reserved = ACTIVE_SESSIONS
            .fetch_update(Ordering::AcqRel, Ordering::Acquire, |active| {
                (active < 2).then_some(active + 1)
            })
            .is_err();
        if reserved {
            recorder.fail_startup("two recording workers are still active".into());
            return recorder;
        }
        let sides = u64::from(admission.local_audio) + u64::from(admission.remote_audio);
        let capacity = audio_queue_capacity(spec.sample_rate, spec.block_samples, sides);
        let records_audio = recording && matches!(mode.as_str(), "av" | "audio");
        let records_video = recording && matches!(mode.as_str(), "av" | "video");
        let shared = WorkerShared {
            _lease: Arc::new(WorkerLease),
            spec: Arc::new(spec),
            directory: Arc::new(SessionDirectory {
                root: record_root,
                created: OnceLock::new(),
            }),
            cancelled: recorder.cancelled.clone(),
            status: recorder.status.clone(),
            known_paths: recorder.known_paths.clone(),
        };
        if records_audio {
            let (sender, receiver) = mpsc::sync_channel(capacity);
            let shared = shared.clone();
            match spawn_worker("rusty-lola-rec-audio", move || audio::run(receiver, shared)) {
                Ok(worker) => {
                    recorder.audio_sender = Some(sender);
                    recorder.audio_worker = Some(worker);
                }
                Err(error) => recorder.fail_startup(error.to_string()),
            }
        }
        // Without an audio worker this one still creates the session directory.
        if records_video || preview_root.is_some() || !records_audio {
            let (sender, receiver) = mpsc::sync_channel(QUEUE_CAPACITY);
            match spawn_worker("rusty-lola-rec-video", move || {
                video::run(receiver, shared, preview_root)
            }) {
                Ok(worker) => {
                    recorder.video_sender = Some(sender);
                    recorder.video_worker = Some(worker);
                }
                Err(error) => recorder.fail_startup(error.to_string()),
            }
        }
        recorder
    }

    /// A recorder without workers: everything admitted counts as dropped.
    fn idle(admission: RecordAdmission) -> Self {
        Self {
            audio_sender: None,
            video_sender: None,
            audio_worker: None,
            video_worker: None,
            startup_error: None,
            pending: Default::default(),
            cancelled: Default::default(),
            admission,
            recording: false,
            status: Default::default(),
            clock: Instant::now(),
            known_paths: Default::default(),
        }
    }

    fn fail_startup(&mut self, error: String) {
        let text = format!("recording worker unavailable: {error}");
        if self.admission.local_audio || self.admission.remote_audio {
            self.status.fail_audio(&text);
        }
        if self.admission.local_video || self.admission.remote_video {
            self.status.fail_video(&text);
        }
        self.startup_error = Some(text);
    }

    /// Frame index times count from here.
    pub(crate) fn start_media_clock(&mut self) {
        self.clock = Instant::now();
    }

    /// Recording health so far.
    pub fn status(&self) -> RecordingStatus {
        self.status.snapshot()
    }

    /// Non-blocking form of [`Self::status`] for the session thread.
    pub(crate) fn copy_status(&self, target: &mut Option<RecordingStatus>) {
        if self.recording {
            self.status.copy_into(target);
        }
    }

    /// Queues a block to follow the previous one of its side.
    pub fn write_audio(&mut self, side: &str, pcm: &[u8]) {
        self.queue_audio(side, None, pcm);
    }

    /// Queues a block for its place in the stream; see
    /// [`DualStreamRecorder::write_audio_at`]. Never blocks or allocates.
    pub fn write_audio_at(&mut self, side: &str, block_position: u64, pcm: &[u8]) {
        self.queue_audio(side, Some(block_position), pcm);
    }

    fn queue_audio(&mut self, side: &str, position: Option<u64>, pcm: &[u8]) {
        let remote = side.eq_ignore_ascii_case("remote");
        if pcm.is_empty() || !self.admission.audio(remote) {
            return;
        }
        let queued = pcm.len() <= 1025
            && self.audio_sender.as_ref().is_some_and(|sender| {
                let mut block = [0; 1025];
                block[..pcm.len()].copy_from_slice(pcm);
                sender
                    .try_send(AudioJob {
                        remote,
                        position,
                        pcm: block,
                        length: pcm.len(),
                    })
                    .is_ok()
            });
        if !queued {
            self.status.audio_drops.fetch_add(1, Ordering::Relaxed);
        }
    }

    /// Queues a frame, taking it over so the caller copies nothing.
    pub fn write_video_frame(
        &mut self,
        side: &str,
        pixels: impl Into<Arc<Vec<u8>>>,
        width: u32,
        height: u32,
    ) {
        let remote = side.eq_ignore_ascii_case("remote");
        if !self.admission.video(remote) {
            return;
        }
        let pixels = pixels.into();
        if pixels.len() > MAX_VIDEO_BYTES {
            self.drop_video();
            return;
        }
        let Some(slot) = self.reserve() else {
            return;
        };
        let time_ms = self.clock.elapsed().as_millis() as u64;
        self.enqueue(VideoJob {
            _slot: slot,
            payload: VideoPayload::Frame {
                remote,
                time_ms,
                pixels,
                width,
                height,
            },
        });
    }
    pub(crate) fn write_preview_frame(
        &mut self,
        frame_index: u32,
        pixels: impl Into<Arc<Vec<u8>>>,
    ) {
        if !self.admission.previews {
            return;
        }
        let pixels = pixels.into();
        if pixels.is_empty() || pixels.len() > MAX_VIDEO_BYTES {
            self.drop_video();
            return;
        }
        let Some(slot) = self.reserve() else {
            return;
        };
        self.enqueue(VideoJob {
            _slot: slot,
            payload: VideoPayload::Preview {
                file_name: format!("preview_{frame_index:04}.raw"),
                pixels,
            },
        });
    }
    fn drop_video(&self) {
        self.status.video_drops.fetch_add(1, Ordering::Relaxed);
    }
    fn reserve(&mut self) -> Option<QueueSlot> {
        #[allow(deprecated)]
        let slot_unavailable = self.video_sender.is_none()
            || self
                .pending
                .fetch_update(Ordering::AcqRel, Ordering::Acquire, |count| {
                    (count < QUEUE_CAPACITY).then_some(count + 1)
                })
                .is_err();
        if slot_unavailable {
            self.drop_video();
            return None;
        }
        Some(QueueSlot(self.pending.clone()))
    }
    fn enqueue(&mut self, job: VideoJob) {
        if self
            .video_sender
            .as_ref()
            .is_none_or(|sender| sender.try_send(job).is_err())
        {
            self.drop_video();
        }
    }
    pub fn close_checked(mut self) -> DualRecordFinalize {
        self.finish()
    }
}

fn spawn_worker(
    name: &str,
    run: impl FnOnce() -> DualRecordFinalize + Send + 'static,
) -> std::io::Result<Worker> {
    std::thread::Builder::new().name(name.into()).spawn(run)
}

impl RecordAdmission {
    fn new(
        mode: &str,
        local_audio: bool,
        remote_audio: bool,
        local_video: bool,
        remote_video: bool,
        previews: bool,
    ) -> Self {
        let audio = mode == "av" || mode == "audio";
        let video = mode == "av" || mode == "video";
        Self {
            local_audio: audio && local_audio,
            remote_audio: audio && remote_audio,
            local_video: video && local_video,
            remote_video: video && remote_video,
            previews,
        }
    }

    fn audio(self, remote: bool) -> bool {
        if remote {
            self.remote_audio
        } else {
            self.local_audio
        }
    }

    fn video(self, remote: bool) -> bool {
        if remote {
            self.remote_video
        } else {
            self.local_video
        }
    }
}

fn session_directory(root: &Path, kind: &str) -> Result<PathBuf, String> {
    fs::create_dir_all(root)
        .map_err(|error| format!("create {kind} root {}: {error}", root.display()))?;
    tempfile::Builder::new()
        .prefix("session-")
        .tempdir_in(root)
        .map(|directory| directory.keep())
        .map_err(|error| format!("create {kind} session directory: {error}"))
}

impl Drop for SessionRecorder {
    fn drop(&mut self) {
        if self.audio_worker.is_some() || self.video_worker.is_some() {
            let _ = self.finish();
        }
    }
}
fn side(remote: bool) -> &'static str {
    if remote {
        "remote"
    } else {
        "local"
    }
}

#[cfg(test)]
mod tests;
