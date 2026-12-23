//! Recording health shared between the workers and the session while it runs.
use crate::station::sync::lock_unpoison;
use serde::Serialize;
use std::sync::{
    atomic::{AtomicBool, AtomicU64, Ordering},
    Mutex,
};

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize)]
pub struct RecordingCounters {
    pub audio_failed: bool,
    pub video_failed: bool,
    pub audio_drops: u64,
    pub video_drops: u64,
    /// Blocks of silence written where no audio block existed.
    pub local_padded_blocks: u64,
    pub remote_padded_blocks: u64,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct RecordingStatus {
    #[serde(flatten)]
    pub counters: RecordingCounters,
    pub first_error: Option<String>,
}

#[derive(Debug, Default)]
pub(super) struct SharedStatus {
    audio_failed: AtomicBool,
    video_failed: AtomicBool,
    /// Frames cannot be written at the moment; unlike a failure this can end.
    video_failing: AtomicBool,
    pub(super) audio_drops: AtomicU64,
    pub(super) video_drops: AtomicU64,
    pub(super) local_padded_blocks: AtomicU64,
    pub(super) remote_padded_blocks: AtomicU64,
    first_error: Mutex<Option<String>>,
}

impl SharedStatus {
    pub(super) fn fail_audio(&self, error: &str) {
        self.fail(&self.audio_failed, error);
    }

    pub(super) fn fail_video(&self, error: &str) {
        self.fail(&self.video_failed, error);
    }

    /// Marks video writes as failing with `error`, or as working again with `None`.
    pub(super) fn set_video_failing(&self, error: Option<&str>) {
        match error {
            Some(error) => self.fail(&self.video_failing, error),
            None => self.video_failing.store(false, Ordering::Release),
        }
    }

    fn fail(&self, flag: &AtomicBool, error: &str) {
        lock_unpoison(&self.first_error).get_or_insert_with(|| error.to_owned());
        flag.store(true, Ordering::Release);
    }

    fn counters(&self) -> RecordingCounters {
        RecordingCounters {
            audio_failed: self.audio_failed.load(Ordering::Acquire),
            video_failed: self.video_failed.load(Ordering::Acquire)
                || self.video_failing.load(Ordering::Acquire),
            audio_drops: self.audio_drops.load(Ordering::Relaxed),
            video_drops: self.video_drops.load(Ordering::Relaxed),
            local_padded_blocks: self.local_padded_blocks.load(Ordering::Relaxed),
            remote_padded_blocks: self.remote_padded_blocks.load(Ordering::Relaxed),
        }
    }

    pub(super) fn snapshot(&self) -> RecordingStatus {
        RecordingStatus {
            counters: self.counters(),
            first_error: lock_unpoison(&self.first_error).clone(),
        }
    }

    /// Refreshes `target` without waiting for a worker; the error text is copied once.
    pub(super) fn copy_into(&self, target: &mut Option<RecordingStatus>) {
        let target = target.get_or_insert_with(Default::default);
        target.counters = self.counters();
        if target.first_error.is_none() {
            if let Ok(error) = self.first_error.try_lock() {
                target.first_error.clone_from(&error);
            }
        }
    }
}

/// Short text for the progress and status lines; `None` while the recording is healthy.
pub(crate) fn recording_trouble(counter: impl Fn(&str) -> u64) -> Option<String> {
    let mut parts = Vec::new();
    for (key, text) in [
        ("recording_audio_failed", "audio FAILED"),
        ("recording_video_failed", "video FAILED"),
    ] {
        if counter(key) > 0 {
            parts.push(text.to_owned());
        }
    }
    for (key, unit) in [
        ("recording_audio_drops", "audio blocks"),
        ("recording_video_drops", "video frames"),
    ] {
        let dropped = counter(key);
        if dropped > 0 {
            parts.push(format!("{dropped} {unit} dropped"));
        }
    }
    (!parts.is_empty()).then(|| format!("recording: {}", parts.join(", ")))
}
