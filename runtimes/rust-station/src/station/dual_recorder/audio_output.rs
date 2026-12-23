//! One side's WAV output: silence up to each block's position, then the block, in segments.

use crate::audio::{WavError, WavStreamWriter};
use std::path::{Path, PathBuf};

/// Longest single gap written as silence.
const MAX_GAP_SECONDS: u64 = 600;
/// Device PCM silence is zero at every width; the WAV writer stores 8-bit as 0x80.
static SILENCE: [u8; 16 * 1024] = [0; 16 * 1024];

#[derive(Debug, Clone, Copy)]
pub(super) struct PcmFormat {
    pub(super) channels: u16,
    pub(super) sample_rate: u32,
    pub(super) bits_per_sample: u16,
}

impl PcmFormat {
    fn block_align(self) -> usize {
        usize::from(self.channels) * usize::from(self.bits_per_sample / 8)
    }
}

pub(super) struct AudioOutput {
    pub(super) path: PathBuf,
    writer: Option<WavStreamWriter>,
    /// Finished segment files, oldest first.
    pub(super) completed: Vec<PathBuf>,
    completed_bytes: u64,
    written_bytes: usize,
    /// Position following the last block, in blocks since the stream started.
    next_position: u64,
    pub(super) padded_blocks: u64,
    pub(super) failed: bool,
    finalization_attempted: bool,
}

impl AudioOutput {
    pub(super) fn new(path: PathBuf) -> Self {
        Self {
            path,
            writer: None,
            completed: Vec::new(),
            completed_bytes: 0,
            written_bytes: 0,
            next_position: 0,
            padded_blocks: 0,
            failed: false,
            finalization_attempted: false,
        }
    }

    /// Appends `pcm` at `position`, or directly after the last block without one.
    /// Returns true when the gap before it was too long to fill completely.
    pub(super) fn append(
        &mut self,
        position: Option<u64>,
        pcm: &[u8],
        format: PcmFormat,
    ) -> Result<bool, WavError> {
        if self.failed {
            return Ok(false);
        }
        let outcome = self.pad_and_append(position, pcm, format);
        self.failed = outcome.is_err();
        outcome
    }

    fn pad_and_append(
        &mut self,
        position: Option<u64>,
        pcm: &[u8],
        format: PcmFormat,
    ) -> Result<bool, WavError> {
        let position = position.unwrap_or(self.next_position);
        let gap = position.saturating_sub(self.next_position);
        let byte_rate = u64::from(format.sample_rate) * format.block_align() as u64;
        let padded = gap.min(byte_rate * MAX_GAP_SECONDS / pcm.len() as u64);
        self.write_silence(padded * pcm.len() as u64, format)?;
        self.padded_blocks += padded;
        self.append_once(pcm, format)?;
        self.next_position = self.next_position.max(position) + 1;
        Ok(padded < gap)
    }

    fn write_silence(&mut self, mut bytes: u64, format: PcmFormat) -> Result<(), WavError> {
        // Whole frames per chunk, so a segment never ends inside a frame.
        let align = format.block_align().max(1);
        let chunk = match SILENCE.len() / align * align {
            0 => SILENCE.len(),
            length => length,
        };
        while bytes > 0 {
            let length = bytes.min(chunk as u64) as usize;
            self.append_once(&SILENCE[..length], format)?;
            bytes -= length as u64;
        }
        Ok(())
    }

    fn append_once(&mut self, pcm: &[u8], format: PcmFormat) -> Result<(), WavError> {
        let mut result = Err(WavError::DataTooLarge);
        for _ in 0..2 {
            if self.writer.is_none() {
                self.writer = Some(WavStreamWriter::create(
                    &self.path,
                    format.channels,
                    format.sample_rate,
                    format.bits_per_sample,
                )?);
            }
            let writer = self.writer.as_mut().expect("writer was created");
            result = writer.append(pcm);
            if !matches!(result, Err(WavError::DataTooLarge)) || writer.data_len() == 0 {
                break;
            }
            // A RIFF file cannot exceed 4 GiB, so long sessions continue in a numbered segment.
            self.close_segment()?;
            self.path = segment_path(&self.completed[0], self.completed.len() + 1);
        }
        let current = self.writer.as_ref().map_or(0, WavStreamWriter::data_len);
        self.written_bytes = (self.completed_bytes + current).min(usize::MAX as u64) as usize;
        result
    }

    fn close_segment(&mut self) -> Result<(), WavError> {
        let Some(writer) = self.writer.take() else {
            return Ok(());
        };
        // Record the segment first: its data is on disk even when `finish` fails.
        self.completed_bytes += writer.data_len();
        self.completed.push(self.path.clone());
        writer.finish()
    }

    pub(super) fn bytes(&self) -> usize {
        self.written_bytes
    }

    pub(super) fn finalize(&mut self) -> Result<(), WavError> {
        if self.finalization_attempted {
            return Ok(());
        }
        self.finalization_attempted = true;
        self.close_segment()
    }
}

fn segment_path(first: &Path, segment: usize) -> PathBuf {
    let stem = first.file_stem().unwrap_or_default().to_string_lossy();
    first.with_file_name(format!("{stem}_{segment:02}.wav"))
}
