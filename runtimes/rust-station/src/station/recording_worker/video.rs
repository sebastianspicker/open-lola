//! Video and preview recording worker, with a frame time index per side.
use super::preview::PreviewOutput;
use super::{session_directory, side, DualRecordFinalize, QueueSlot, WorkerShared};
use crate::station::dual_recorder::{DualStreamRecorder, RECENT_VIDEO_PATH_WINDOW};
use crate::station::sync::lock_unpoison;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::Ordering;
use std::sync::mpsc::Receiver;
use std::sync::Arc;

pub(super) struct VideoJob {
    pub(super) _slot: QueueSlot,
    pub(super) payload: VideoPayload,
}

pub(super) enum VideoPayload {
    Frame {
        remote: bool,
        time_ms: u64,
        pixels: Arc<Vec<u8>>,
        width: u32,
        height: u32,
    },
    Preview {
        file_name: String,
        pixels: Arc<Vec<u8>>,
    },
}

/// `frames.csv` beside one side's frames: frame number, session time, file name.
#[derive(Default)]
struct FrameIndex {
    file: Option<fs::File>,
    frames: u32,
    failed: bool,
}

impl FrameIndex {
    fn note(&mut self, frame: &Path, time_ms: u64) -> Option<String> {
        if self.failed {
            return None;
        }
        self.frames += 1;
        let path = frame.with_file_name("frames.csv");
        let error = self.append(&path, frame, time_ms).err()?;
        self.failed = true;
        Some(format!("write frame index {}: {error}", path.display()))
    }

    fn append(&mut self, path: &Path, frame: &Path, time_ms: u64) -> std::io::Result<()> {
        let file = match &mut self.file {
            Some(file) => file,
            empty => {
                let mut file = fs::File::create_new(path)?;
                file.write_all(b"frame,time_ms,file\n")?;
                empty.insert(file)
            }
        };
        let name = frame.file_name().unwrap_or_default().to_string_lossy();
        let line = format!("{},{time_ms},{name}\n", self.frames);
        file.write_all(line.as_bytes())
    }
}

struct VideoOutputs {
    recorder: Option<DualStreamRecorder>,
    previews: Option<PreviewOutput>,
    indexes: [FrameIndex; 2],
    index_warnings: Vec<String>,
}

pub(super) fn run(
    receiver: Receiver<VideoJob>,
    shared: WorkerShared,
    preview_root: Option<PathBuf>,
) -> DualRecordFinalize {
    let (recorder, mut finalized) = shared.open_recorder("video");
    let recorder_warning = recorder
        .as_ref()
        .map_or(finalized.warnings.first(), |recorder| {
            recorder.warnings().first()
        });
    if let Some(warning) = recorder_warning {
        shared.status.fail_video(warning);
    }
    let (previews, warning) = open_previews(preview_root);
    finalized.warnings.extend(warning);
    let mut outputs = VideoOutputs {
        recorder,
        previews,
        indexes: Default::default(),
        index_warnings: Vec::new(),
    };
    for job in receiver {
        if shared.cancelled.load(Ordering::Acquire) {
            break;
        }
        outputs.write(job.payload, &shared);
    }
    if let Some(recorder) = outputs.recorder {
        let completed = recorder.close_checked();
        finalized.result = completed.result;
        finalized.warnings.extend(completed.warnings);
    }
    finalized.warnings.extend(outputs.index_warnings);
    if let Some(previews) = outputs.previews {
        previews.finish(&mut finalized);
    }
    finalized
}

impl VideoOutputs {
    fn write(&mut self, payload: VideoPayload, shared: &WorkerShared) {
        match payload {
            VideoPayload::Frame {
                remote,
                time_ms,
                pixels,
                width,
                height,
            } => {
                let Some(recorder) = self.recorder.as_mut() else {
                    return;
                };
                let failing = recorder.video_failing();
                let written = recorder.write_video_frame(side(remote), &pixels, width, height);
                if failing != recorder.video_failing() {
                    let error = recorder.warnings().last().filter(|_| !failing);
                    shared.status.set_video_failing(error.map(String::as_str));
                }
                let Some(path) = written else {
                    return;
                };
                if let Some(warning) = self.indexes[usize::from(remote)].note(&path, time_ms) {
                    shared.status.fail_video(&warning);
                    self.index_warnings.push(warning);
                }
                keep_known_path(shared, remote, path);
            }
            VideoPayload::Preview { file_name, pixels } => {
                if let Some(previews) = self.previews.as_mut() {
                    previews.write(&file_name, &pixels);
                }
            }
        }
    }
}

/// Kept so a finalize timeout can still report the video outputs.
fn keep_known_path(shared: &WorkerShared, remote: bool, path: PathBuf) {
    let mut known = lock_unpoison(&shared.known_paths);
    let paths = if remote {
        &mut known.remote_video_paths
    } else {
        &mut known.local_video_paths
    };
    if paths.len() == RECENT_VIDEO_PATH_WINDOW {
        paths.remove(0);
    }
    paths.push(path);
}

fn open_previews(root: Option<PathBuf>) -> (Option<PreviewOutput>, Option<String>) {
    let Some(root) = root else {
        return (None, None);
    };
    match session_directory(&root, "preview") {
        Ok(directory) => (Some(PreviewOutput::new(directory)), None),
        Err(warning) => (None, Some(warning)),
    }
}
