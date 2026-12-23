//! Bounded wait for both workers and the merge of what they report.
use super::{DualRecordFinalize, SessionRecorder, Worker, FINALIZE_BASE};
use crate::station::sync::lock_unpoison;
use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};

impl SessionRecorder {
    pub(super) fn finish(&mut self) -> DualRecordFinalize {
        self.audio_sender.take();
        self.video_sender.take();
        let workers = [self.audio_worker.take(), self.video_worker.take()];
        let budget =
            FINALIZE_BASE + Duration::from_secs(1) * self.pending.load(Ordering::Acquire) as u32;
        let deadline = Instant::now() + budget;
        while workers.iter().flatten().any(|worker| !worker.is_finished())
            && Instant::now() < deadline
        {
            std::thread::sleep(Duration::from_millis(2));
        }
        let late = workers
            .each_ref()
            .map(|worker| worker.as_ref().is_some_and(|worker| !worker.is_finished()));
        let [audio, video] = workers.map(|worker| {
            worker.filter(Worker::is_finished).map(|worker| {
                worker.join().unwrap_or_else(|_| DualRecordFinalize {
                    warnings: vec!["recording worker panicked".into()],
                    ..Default::default()
                })
            })
        });
        let mut result = DualRecordFinalize::default();
        if late.contains(&true) {
            self.cancelled.store(true, Ordering::Release);
            // Detached I/O retains its lease: another stalled worker cannot
            // create an unbounded number of threads on subsequent sessions.
            result.result = lock_unpoison(&self.known_paths).clone();
            let warning = format!("recording finalization exceeded {} ms; pending filesystem operation may finish later, evidence incomplete", budget.as_millis());
            if late[0] {
                self.status.fail_audio(&warning);
            }
            if late[1] {
                self.status.fail_video(&warning);
            }
            result.warnings.push(warning);
        }
        if let Some(audio) = audio {
            merge_audio(&mut result, audio);
        }
        if let Some(video) = video {
            merge_video(&mut result, video);
        }
        self.note_incomplete(&mut result);
        result
    }

    fn note_incomplete(&mut self, result: &mut DualRecordFinalize) {
        let status = self.status.snapshot();
        for (dropped, unit) in [
            (status.counters.audio_drops, "audio blocks"),
            (status.counters.video_drops, "video frames"),
        ] {
            if dropped > 0 {
                result.warnings.push(format!(
                    "recording incomplete: {dropped} {unit} dropped by bounded recording queue"
                ));
            }
        }
        result.warnings.extend(self.startup_error.take());
        result.status = self.recording.then_some(status);
    }
}

/// Both workers meet the same directory problems; each is reported once.
fn merge_warnings(into: &mut Vec<String>, warnings: Vec<String>) {
    for warning in warnings {
        if !into.contains(&warning) {
            into.push(warning);
        }
    }
}

fn merge_audio(into: &mut DualRecordFinalize, audio: DualRecordFinalize) {
    let (target, source) = (&mut into.result, audio.result);
    target.local_audio_path = source.local_audio_path;
    target.remote_audio_path = source.remote_audio_path;
    target.local_audio_segments = source.local_audio_segments;
    target.remote_audio_segments = source.remote_audio_segments;
    target.local_audio_bytes = source.local_audio_bytes;
    target.remote_audio_bytes = source.remote_audio_bytes;
    target.local_audio_padded_blocks = source.local_audio_padded_blocks;
    target.remote_audio_padded_blocks = source.remote_audio_padded_blocks;
    merge_warnings(&mut into.warnings, audio.warnings);
}

fn merge_video(into: &mut DualRecordFinalize, video: DualRecordFinalize) {
    let (target, source) = (&mut into.result, video.result);
    target.local_video_paths = source.local_video_paths;
    target.remote_video_paths = source.remote_video_paths;
    target.local_frames = source.local_frames;
    target.remote_frames = source.remote_frames;
    target.local_video_paths_omitted = source.local_video_paths_omitted;
    target.remote_video_paths_omitted = source.remote_video_paths_omitted;
    into.preview_paths = video.preview_paths;
    merge_warnings(&mut into.warnings, video.warnings);
}
