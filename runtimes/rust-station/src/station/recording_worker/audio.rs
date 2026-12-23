//! Audio recording worker: its own queue, so video work never delays a block.
use super::{side, DualRecordFinalize, DualStreamRecorder, WorkerShared};
use crate::station::sync::lock_unpoison;
use std::sync::atomic::Ordering;
use std::sync::mpsc::Receiver;

// Audio stays inline so queueing a block never allocates.
pub(super) struct AudioJob {
    pub(super) remote: bool,
    pub(super) position: Option<u64>,
    pub(super) pcm: [u8; 1025],
    pub(super) length: usize,
}

pub(super) fn run(receiver: Receiver<AudioJob>, shared: WorkerShared) -> DualRecordFinalize {
    let (mut recorder, mut finalized) = shared.open_recorder("audio");
    if let Some(recorder) = recorder.as_ref() {
        let paths = recorder.audio_paths();
        let mut known = lock_unpoison(&shared.known_paths);
        known.local_audio_path = paths.local_audio_path;
        known.remote_audio_path = paths.remote_audio_path;
        if let Some(warning) = recorder.warnings().first() {
            shared.status.fail_audio(warning);
        }
    } else if let Some(warning) = finalized.warnings.first() {
        shared.status.fail_audio(warning);
    }
    for job in receiver {
        if shared.cancelled.load(Ordering::Acquire) {
            break;
        }
        if let Some(recorder) = recorder.as_mut() {
            write_job(recorder, &job, &shared);
        }
    }
    if let Some(recorder) = recorder {
        let known_warnings = recorder.warnings().len();
        let completed = recorder.close_checked();
        if let Some(warning) = completed.warnings.get(known_warnings) {
            shared.status.fail_audio(warning);
        }
        finalized.result = completed.result;
        finalized.warnings.extend(completed.warnings);
    }
    finalized
}

fn write_job(recorder: &mut DualStreamRecorder, job: &AudioJob, shared: &WorkerShared) {
    let failed = recorder.audio_failed();
    let pcm = &job.pcm[..job.length];
    match job.position {
        Some(position) => recorder.write_audio_at(side(job.remote), position, pcm),
        None => recorder.write_audio(side(job.remote), pcm),
    }
    if !failed && recorder.audio_failed() {
        if let Some(warning) = recorder.warnings().last() {
            shared.status.fail_audio(warning);
        }
    }
    let (local, remote) = recorder.padded_blocks();
    shared
        .status
        .local_padded_blocks
        .store(local, Ordering::Relaxed);
    shared
        .status
        .remote_padded_blocks
        .store(remote, Ordering::Relaxed);
}
