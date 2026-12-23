//! Split multichannel PCM WAV into mono Track_N files.

use super::wav::{open_wav, WavError, WavSource, WavStreamWriter};
use std::io::Read;
use std::path::{Path, PathBuf};
use thiserror::Error;

#[derive(Debug, Error)]
pub enum WavSplitError {
    #[error(transparent)]
    Wav(#[from] WavError),
    #[error("input must have at least 2 channels")]
    Mono,
    #[error("io: {0}")]
    Io(#[from] std::io::Error),
    #[error("{0} already exists; pass --overwrite to replace it")]
    Exists(PathBuf),
    #[error("{0} is the input file")]
    OutputIsInput(PathBuf),
    #[error("{0}: {1}")]
    Track(PathBuf, WavError),
}

/// Sample bytes held in memory at a time.
const CHUNK_BYTES: usize = 64 * 1024;

/// Split multichannel PCM WAV into `{stem}_Track_{n}.wav` mono files (1-based).
/// Existing files are replaced only with `overwrite`; the input never is.
pub fn split_wav(
    src: impl AsRef<Path>,
    out_dir: Option<&Path>,
    overwrite: bool,
) -> Result<Vec<PathBuf>, WavSplitError> {
    let src = src.as_ref();
    let source = open_wav(src)?;
    if source.channels < 2 {
        return Err(WavSplitError::Mono);
    }
    let out_dir = out_dir.unwrap_or_else(|| src.parent().unwrap_or(Path::new(".")));
    std::fs::create_dir_all(out_dir)?;
    let stem = src.file_stem().and_then(|s| s.to_str()).unwrap_or("track");
    let paths: Vec<PathBuf> = (1..=source.channels)
        .map(|track| out_dir.join(format!("{stem}_Track_{track}.wav")))
        .collect();
    // Checked before the first file is created, so a refusal leaves nothing behind.
    for path in &paths {
        if same_file(src, path) {
            return Err(WavSplitError::OutputIsInput(path.clone()));
        }
        if !overwrite && path.symlink_metadata().is_ok() {
            return Err(WavSplitError::Exists(path.clone()));
        }
    }
    write_tracks(source, &paths, overwrite)?;
    Ok(paths)
}

fn write_tracks(
    mut source: WavSource,
    paths: &[PathBuf],
    overwrite: bool,
) -> Result<(), WavSplitError> {
    let mut writers = Vec::with_capacity(paths.len());
    for path in paths {
        let (rate, bits) = (source.sample_rate, source.bits_per_sample);
        let writer = if overwrite {
            WavStreamWriter::create(path, 1, rate, bits)
        } else {
            WavStreamWriter::create_new(path, 1, rate, bits)
        };
        let writer = writer.map_err(|error| WavSplitError::Track(path.clone(), error))?;
        writers.push(writer);
    }
    let width = usize::from(source.bits_per_sample / 8);
    let frame_size = paths.len() * width;
    let mut buffer = vec![0; (CHUNK_BYTES / frame_size).max(1) * frame_size];
    let mut remaining = source.data_len / frame_size * frame_size;
    let mut track = Vec::with_capacity(buffer.len() / paths.len());
    while remaining > 0 {
        let length = remaining.min(buffer.len());
        let chunk = &mut buffer[..length];
        source.file.read_exact(chunk)?;
        // The writer takes signed samples; 8-bit WAV data is unsigned.
        if width == 1 {
            chunk.iter_mut().for_each(|b| *b ^= 0x80);
        }
        for (channel, (writer, path)) in writers.iter_mut().zip(paths).enumerate() {
            track.clear();
            for frame in chunk.chunks_exact(frame_size) {
                track.extend_from_slice(&frame[channel * width..][..width]);
            }
            writer
                .append(&track)
                .map_err(|error| WavSplitError::Track(path.clone(), error))?;
        }
        remaining -= length;
    }
    for (writer, path) in writers.into_iter().zip(paths) {
        writer
            .finish()
            .map_err(|error| WavSplitError::Track(path.clone(), error))?;
    }
    Ok(())
}

#[cfg(unix)]
fn same_file(input: &Path, output: &Path) -> bool {
    use std::os::unix::fs::MetadataExt;
    let identity = |path: &Path| {
        std::fs::metadata(path)
            .ok()
            .map(|data| (data.dev(), data.ino()))
    };
    identity(output).is_some_and(|output| Some(output) == identity(input))
}

#[cfg(not(unix))]
fn same_file(input: &Path, output: &Path) -> bool {
    std::fs::canonicalize(output)
        .ok()
        .is_some_and(|output| std::fs::canonicalize(input).ok() == Some(output))
}
