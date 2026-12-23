//! Dual local/remote stream recorder (`_Local` / `_Remote` file suffixes).

use crate::video::{decode_jpeg, encode_frame_jpeg};
use image::{ColorType, ImageFormat};
use std::collections::VecDeque;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};

mod audio_output;
use audio_output::{AudioOutput, PcmFormat};

#[derive(Debug, Clone, Default)]
pub struct DualRecordResult {
    pub local_audio_path: Option<PathBuf>,
    pub remote_audio_path: Option<PathBuf>,
    /// Follow-on WAV files (`_02`, `_03`, ...) started at the 4 GiB RIFF limit.
    pub local_audio_segments: Vec<PathBuf>,
    pub remote_audio_segments: Vec<PathBuf>,
    pub local_video_paths: Vec<PathBuf>,
    pub remote_video_paths: Vec<PathBuf>,
    pub local_frames: u32,
    pub remote_frames: u32,
    pub local_audio_bytes: usize,
    pub remote_audio_bytes: usize,
    /// Blocks of silence written where no audio block existed.
    pub local_audio_padded_blocks: u64,
    pub remote_audio_padded_blocks: u64,
    pub local_video_paths_omitted: u32,
    pub remote_video_paths_omitted: u32,
}

#[derive(Debug, Clone, Default)]
pub struct DualRecordFinalize {
    pub result: DualRecordResult,
    /// Preview files that were successfully completed by the recording worker.
    pub preview_paths: Vec<PathBuf>,
    pub warnings: Vec<String>,
    /// Final status of a session recording; `None` when nothing was to be recorded.
    pub status: Option<crate::station::recording_worker::RecordingStatus>,
}

impl DualRecordResult {
    pub fn all_paths(&self) -> Vec<String> {
        let mut out = Vec::new();
        if let Some(p) = &self.local_audio_path {
            out.push(p.display().to_string());
        }
        if let Some(p) = &self.remote_audio_path {
            out.push(p.display().to_string());
        }
        for p in self
            .local_audio_segments
            .iter()
            .chain(&self.remote_audio_segments)
        {
            out.push(p.display().to_string());
        }
        for p in &self.local_video_paths {
            out.push(p.display().to_string());
        }
        for p in &self.remote_video_paths {
            out.push(p.display().to_string());
        }
        out
    }
}

/// Failed frames in a row after which a side counts as failing.
const VIDEO_FAILURE_LIMIT: u32 = 3;
/// Number of newest video paths retained in each finalize result.
pub const RECENT_VIDEO_PATH_WINDOW: usize = 128;

/// Record local and remote streams to `_Local` / `_Remote` files.
pub struct DualStreamRecorder {
    out_dir: PathBuf,
    format: PcmFormat,
    record_audio: bool,
    record_video: bool,
    record_local_video: bool,
    record_remote_video: bool,
    video_format: String,
    local_audio: Option<AudioOutput>,
    remote_audio: Option<AudioOutput>,
    local_video: VecDeque<PathBuf>,
    remote_video: VecDeque<PathBuf>,
    local_video_paths_omitted: u32,
    remote_video_paths_omitted: u32,
    local_i: u32,
    remote_i: u32,
    video_write_failures: u32,
    /// Failed frames since the last good one, local then remote.
    video_failures_in_a_row: [u32; 2],
    closed: bool,
    warnings: Vec<String>,
}

impl DualStreamRecorder {
    #[allow(clippy::too_many_arguments)]
    pub fn with_options(
        out_dir: impl AsRef<Path>,
        sample_rate: u32,
        channels: u16,
        bits_per_sample: u16,
        stem: &str,
        mode: &str,
        record_local_audio: bool,
        record_remote_audio: bool,
        record_local_video: bool,
        record_remote_video: bool,
        video_format: &str,
    ) -> Self {
        let out_dir = out_dir.as_ref().to_path_buf();
        let mut warnings = Vec::new();
        if let Err(error) = fs::create_dir_all(&out_dir) {
            warnings.push(format!(
                "create recording directory {}: {error}",
                out_dir.display()
            ));
        }
        let mode_l = mode.trim().to_ascii_lowercase();
        let record_audio = mode_l == "av" || mode_l == "audio";
        let record_video = mode_l == "av" || mode_l == "video";
        if record_video {
            for path in [out_dir.join("local"), out_dir.join("remote")] {
                if let Err(error) = fs::create_dir_all(&path) {
                    warnings.push(format!(
                        "create recording directory {}: {error}",
                        path.display()
                    ));
                }
            }
        }
        let stem = if stem.is_empty() { "session" } else { stem };
        let local_audio = (record_audio && record_local_audio)
            .then(|| AudioOutput::new(out_dir.join(format!("{stem}_Local.wav"))));
        let remote_audio = (record_audio && record_remote_audio)
            .then(|| AudioOutput::new(out_dir.join(format!("{stem}_Remote.wav"))));
        Self {
            out_dir,
            format: PcmFormat {
                channels,
                sample_rate,
                bits_per_sample,
            },
            record_audio,
            record_video,
            record_local_video,
            record_remote_video,
            video_format: video_format.trim().to_ascii_lowercase(),
            local_audio,
            remote_audio,
            local_video: VecDeque::with_capacity(RECENT_VIDEO_PATH_WINDOW),
            remote_video: VecDeque::with_capacity(RECENT_VIDEO_PATH_WINDOW),
            local_video_paths_omitted: 0,
            remote_video_paths_omitted: 0,
            local_i: 0,
            remote_i: 0,
            video_write_failures: 0,
            video_failures_in_a_row: [0; 2],
            closed: false,
            warnings,
        }
    }

    /// The WAV paths this recorder writes, known before finalization.
    pub fn audio_paths(&self) -> DualRecordResult {
        DualRecordResult {
            local_audio_path: self.local_audio.as_ref().map(|output| output.path.clone()),
            remote_audio_path: self.remote_audio.as_ref().map(|output| output.path.clone()),
            ..Default::default()
        }
    }

    /// Appends a block directly after the previous one of its side.
    pub fn write_audio(&mut self, side: &str, pcm: &[u8]) {
        self.write_block(side, None, pcm);
    }

    /// Appends a block at `block_position`, counted in blocks since the stream
    /// started; missing blocks before it are written as silence.
    pub fn write_audio_at(&mut self, side: &str, block_position: u64, pcm: &[u8]) {
        self.write_block(side, Some(block_position), pcm);
    }

    fn write_block(&mut self, side: &str, position: Option<u64>, pcm: &[u8]) {
        if self.closed || !self.record_audio || pcm.is_empty() {
            return;
        }
        let (side, output) = if side.eq_ignore_ascii_case("remote") {
            ("remote", self.remote_audio.as_mut())
        } else {
            ("local", self.local_audio.as_mut())
        };
        let Some(output) = output else {
            return;
        };
        match output.append(position, pcm, self.format) {
            Ok(false) => {}
            Ok(true) => self.warnings.push(format!(
                "recording incomplete: a {side} audio gap over 10 minutes was shortened"
            )),
            Err(error) => self.warnings.push(format!(
                "write {side} WAV {}: {error}",
                output.path.display()
            )),
        }
    }

    pub(crate) fn audio_failed(&self) -> bool {
        [&self.local_audio, &self.remote_audio]
            .into_iter()
            .flatten()
            .any(|output| output.failed)
    }

    /// Whether a side keeps failing, as opposed to losing single damaged frames.
    pub(crate) fn video_failing(&self) -> bool {
        self.video_failures_in_a_row
            .iter()
            .any(|failures| *failures >= VIDEO_FAILURE_LIMIT)
    }

    pub(crate) fn warnings(&self) -> &[String] {
        &self.warnings
    }

    /// Silent blocks written so far, local then remote.
    pub(crate) fn padded_blocks(&self) -> (u64, u64) {
        let padded =
            |output: &Option<AudioOutput>| output.as_ref().map_or(0, |output| output.padded_blocks);
        (padded(&self.local_audio), padded(&self.remote_audio))
    }

    pub fn write_video_frame(
        &mut self,
        side: &str,
        pixels: &[u8],
        width: u32,
        height: u32,
    ) -> Option<PathBuf> {
        if self.closed || !self.record_video || pixels.is_empty() {
            return None;
        }
        let remote = side.eq_ignore_ascii_case("remote");
        if remote && !self.record_remote_video {
            return None;
        }
        if !remote && !self.record_local_video {
            return None;
        }
        let (subdir, idx) = if remote {
            ("remote", self.remote_i + 1)
        } else {
            ("local", self.local_i + 1)
        };
        let extension = match self.video_format.as_str() {
            "raw" | "bin" => "bin",
            "png" => "png",
            "bmp" => "bmp",
            _ => "jpg",
        };
        let path = self
            .out_dir
            .join(subdir)
            .join(format!("frame_{idx:04}.{extension}"));
        match write_video_file(&path, pixels, width, height, extension) {
            Ok(()) => {
                self.video_failures_in_a_row[usize::from(remote)] = 0;
                if remote {
                    self.remote_i = idx;
                    retain_recent_path(
                        &mut self.remote_video,
                        &mut self.remote_video_paths_omitted,
                        path.clone(),
                    );
                } else {
                    self.local_i = idx;
                    retain_recent_path(
                        &mut self.local_video,
                        &mut self.local_video_paths_omitted,
                        path.clone(),
                    );
                }
                Some(path)
            }
            Err(error) => {
                // One bad frame (e.g. a corrupt peer JPEG) must not end video recording.
                self.video_write_failures += 1;
                self.video_failures_in_a_row[usize::from(remote)] += 1;
                if self.video_write_failures == 1 {
                    self.warnings
                        .push(format!("write video frame {}: {error}", path.display()));
                }
                None
            }
        }
    }

    pub fn close_checked(mut self) -> DualRecordFinalize {
        self.finalize_checked()
    }

    fn finalize_checked(&mut self) -> DualRecordFinalize {
        self.closed = true;
        if self.video_write_failures > 1 {
            self.warnings.push(format!(
                "recording incomplete: {} video frames failed to write",
                self.video_write_failures
            ));
        }
        let mut result = DualRecordResult {
            local_frames: self.local_i,
            remote_frames: self.remote_i,
            local_audio_bytes: self.local_audio.as_ref().map_or(0, AudioOutput::bytes),
            remote_audio_bytes: self.remote_audio.as_ref().map_or(0, AudioOutput::bytes),
            local_video_paths: self.local_video.iter().cloned().collect(),
            remote_video_paths: self.remote_video.iter().cloned().collect(),
            local_video_paths_omitted: self.local_video_paths_omitted,
            remote_video_paths_omitted: self.remote_video_paths_omitted,
            ..Default::default()
        };
        (
            result.local_audio_padded_blocks,
            result.remote_audio_padded_blocks,
        ) = self.padded_blocks();
        finalize_audio_output(
            self.local_audio.as_mut(),
            "local",
            &mut result.local_audio_path,
            &mut result.local_audio_segments,
            &mut self.warnings,
        );
        finalize_audio_output(
            self.remote_audio.as_mut(),
            "remote",
            &mut result.remote_audio_path,
            &mut result.remote_audio_segments,
            &mut self.warnings,
        );
        DualRecordFinalize {
            result,
            preview_paths: Vec::new(),
            warnings: self.warnings.clone(),
            status: None,
        }
    }
}

fn retain_recent_path(paths: &mut VecDeque<PathBuf>, omitted: &mut u32, path: PathBuf) {
    if paths.len() == RECENT_VIDEO_PATH_WINDOW {
        paths.pop_front();
        *omitted = omitted.saturating_add(1);
    }
    paths.push_back(path);
}

fn finalize_audio_output(
    output: Option<&mut AudioOutput>,
    side: &str,
    destination: &mut Option<PathBuf>,
    segments: &mut Vec<PathBuf>,
    warnings: &mut Vec<String>,
) {
    let Some(output) = output else {
        return;
    };
    if let Err(error) = output.finalize() {
        warnings.push(format!(
            "finalize {side} WAV {}: {error}",
            output.path.display()
        ));
    }
    *destination = output.completed.first().cloned();
    *segments = output.completed.iter().skip(1).cloned().collect();
}

impl Drop for DualStreamRecorder {
    fn drop(&mut self) {
        if !self.closed {
            let _ = self.finalize_checked();
        }
    }
}

fn write_video_file(
    path: &Path,
    pixels: &[u8],
    width: u32,
    height: u32,
    extension: &str,
) -> Result<(), String> {
    let mut file = fs::File::create_new(path).map_err(|error| error.to_string())?;
    let written = write_video_payload(&mut file, pixels, width, height, extension);
    if written.is_err() {
        drop(file);
        let _ = fs::remove_file(path);
    }
    written
}

fn write_video_payload(
    file: &mut fs::File,
    pixels: &[u8],
    width: u32,
    height: u32,
    extension: &str,
) -> Result<(), String> {
    if extension == "bin" {
        return file.write_all(pixels).map_err(|error| error.to_string());
    }
    let mono_len = width as usize * height as usize;
    let rgb_len = mono_len * 3;
    // The peer chooses the bytes: a raw picture may begin like a JPEG.
    let is_jpeg = pixels.starts_with(&[0xff, 0xd8]) && ![mono_len, rgb_len].contains(&pixels.len());
    if extension == "jpg" && is_jpeg {
        return file.write_all(pixels).map_err(|error| error.to_string());
    }

    let decoded;
    let (raw, color_type, pixel_format) = if is_jpeg {
        decoded = decode_jpeg(pixels).map_err(|error| error.to_string())?;
        if (decoded.width, decoded.height) != (width, height) {
            return Err(format!(
                "JPEG of {}x{} in a {width}x{height} video",
                decoded.width, decoded.height
            ));
        }
        let color_type = if decoded.mode == "L" {
            ColorType::L8
        } else {
            ColorType::Rgb8
        };
        let pixel_format = if color_type == ColorType::Rgb8 {
            "RGB24"
        } else {
            "Mono8"
        };
        (decoded.pixels.as_slice(), color_type, pixel_format)
    } else {
        if pixels.len() >= rgb_len {
            (&pixels[..rgb_len], ColorType::Rgb8, "RGB24")
        } else if pixels.len() >= mono_len {
            (&pixels[..mono_len], ColorType::L8, "Mono8")
        } else {
            return Err(format!(
                "video payload has {} bytes; expected at least {mono_len}",
                pixels.len()
            ));
        }
    };

    match extension {
        "jpg" => file
            .write_all(
                &encode_frame_jpeg(raw, width, height, pixel_format, 90)
                    .map_err(|error| error.to_string())?,
            )
            .map_err(|error| error.to_string()),
        "png" => {
            image::write_buffer_with_format(file, raw, width, height, color_type, ImageFormat::Png)
                .map_err(|error| error.to_string())
        }
        "bmp" => {
            image::write_buffer_with_format(file, raw, width, height, color_type, ImageFormat::Bmp)
                .map_err(|error| error.to_string())
        }
        _ => Err(format!(
            "unsupported video recording extension `{extension}`"
        )),
    }
}
