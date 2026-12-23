//! Minimal PCM WAV read/write (RIFF).

use std::fs::File;
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::Path;
use thiserror::Error;

#[derive(Debug, Error)]
pub enum WavError {
    #[error("io: {0}")]
    Io(#[from] std::io::Error),
    #[error("not a RIFF/WAVE file")]
    NotRiff,
    #[error("missing fmt or data chunk")]
    MissingChunk,
    #[error("only PCM supported, format={0}")]
    NotPcm(u16),
    #[error("unsupported sample width {0}")]
    BadWidth(u16),
    #[error("WAV data exceeds the RIFF size limit")]
    DataTooLarge,
}

#[derive(Debug, Clone)]
pub struct WavData {
    pub channels: u16,
    pub sample_rate: u32,
    pub bits_per_sample: u16,
    pub pcm: Vec<u8>,
}

/// Incremental PCM WAV writer. Sizes are patched about once per second of
/// audio and finally by [`finish`](Self::finish). Device PCM is signed; 8-bit
/// WAV samples are unsigned, so 8-bit data is converted on write and on read.
pub struct WavStreamWriter {
    file: File,
    bits_per_sample: u16,
    byte_rate: u32,
    data_len: u64,
    patched_len: u64,
}

impl WavStreamWriter {
    pub fn create(
        path: impl AsRef<Path>,
        channels: u16,
        sample_rate: u32,
        bits_per_sample: u16,
    ) -> Result<Self, WavError> {
        let mut output = std::fs::OpenOptions::new();
        output.write(true).create(true);
        Self::open(
            path.as_ref(),
            output,
            channels,
            sample_rate,
            bits_per_sample,
        )
    }

    /// Like [`create`](Self::create), but refuses a path that already exists.
    pub(crate) fn create_new(
        path: &Path,
        channels: u16,
        sample_rate: u32,
        bits_per_sample: u16,
    ) -> Result<Self, WavError> {
        let mut output = std::fs::OpenOptions::new();
        output.write(true).create_new(true);
        Self::open(path, output, channels, sample_rate, bits_per_sample)
    }

    fn open(
        path: &Path,
        mut output: std::fs::OpenOptions,
        channels: u16,
        sample_rate: u32,
        bits_per_sample: u16,
    ) -> Result<Self, WavError> {
        if !supported_width(bits_per_sample) {
            return Err(WavError::BadWidth(bits_per_sample));
        }
        let bytes_per_sample = u32::from(bits_per_sample / 8);
        let block_align = channels
            .checked_mul(bits_per_sample / 8)
            .ok_or(WavError::DataTooLarge)?;
        let byte_rate = sample_rate
            .checked_mul(u32::from(channels))
            .and_then(|rate| rate.checked_mul(bytes_per_sample))
            .ok_or(WavError::DataTooLarge)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            output
                .mode(0o600)
                .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC);
        }
        #[cfg(windows)]
        {
            use std::os::windows::fs::OpenOptionsExt;
            output.custom_flags(0x00200000); // FILE_FLAG_OPEN_REPARSE_POINT
        }
        let mut file = output.open(path)?;
        if !file.metadata()?.is_file() {
            return Err(std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                "WAV output must be a regular file",
            )
            .into());
        }
        file.set_len(0)?;
        write_header(
            &mut file,
            channels,
            sample_rate,
            bits_per_sample,
            byte_rate,
            block_align,
        )?;
        Ok(Self {
            file,
            bits_per_sample,
            byte_rate,
            data_len: 0,
            patched_len: 0,
        })
    }

    pub fn append(&mut self, pcm: &[u8]) -> Result<(), WavError> {
        // Even, so a pad byte never pushes the RIFF size past u32::MAX.
        const MAX_DATA_LEN: u64 = u32::MAX as u64 - 37;
        let appended_len = self
            .data_len
            .checked_add(pcm.len() as u64)
            .ok_or(WavError::DataTooLarge)?;
        if appended_len > MAX_DATA_LEN {
            return Err(WavError::DataTooLarge);
        }
        if self.bits_per_sample == 8 {
            let unsigned: Vec<u8> = pcm.iter().map(|b| b ^ 0x80).collect();
            write_pcm(&mut self.file, &unsigned, &mut self.data_len)?;
        } else {
            write_pcm(&mut self.file, pcm, &mut self.data_len)?;
        }
        // Keeps the file readable if the process dies before `finish`.
        if self.data_len - self.patched_len >= u64::from(self.byte_rate.max(1)) {
            // A failed patch is retried next interval and by `finish`; the PCM is already on disk.
            let _ = self.write_sizes(0);
            self.file.seek(SeekFrom::End(0))?;
        }
        Ok(())
    }

    pub fn data_len(&self) -> u64 {
        self.data_len
    }

    pub fn finish(mut self) -> Result<(), WavError> {
        let padding = (self.data_len % 2) as u32;
        if padding != 0 {
            self.file.write_all(&[0])?;
        }
        self.write_sizes(padding)?;
        self.file.sync_all()?;
        Ok(())
    }

    fn write_sizes(&mut self, padding: u32) -> Result<(), WavError> {
        let data_len = self.data_len as u32;
        self.file.seek(SeekFrom::Start(4))?;
        self.file
            .write_all(&(36 + data_len + padding).to_le_bytes())?;
        self.file.seek(SeekFrom::Start(40))?;
        self.file.write_all(&data_len.to_le_bytes())?;
        self.patched_len = self.data_len;
        Ok(())
    }
}

fn supported_width(bits_per_sample: u16) -> bool {
    matches!(bits_per_sample, 8 | 16 | 24 | 32)
}

fn write_header(
    file: &mut File,
    channels: u16,
    sample_rate: u32,
    bits_per_sample: u16,
    byte_rate: u32,
    block_align: u16,
) -> Result<(), WavError> {
    file.write_all(b"RIFF")?;
    file.write_all(&0u32.to_le_bytes())?;
    file.write_all(b"WAVEfmt ")?;
    file.write_all(&16u32.to_le_bytes())?;
    file.write_all(&1u16.to_le_bytes())?;
    file.write_all(&channels.to_le_bytes())?;
    file.write_all(&sample_rate.to_le_bytes())?;
    file.write_all(&byte_rate.to_le_bytes())?;
    file.write_all(&block_align.to_le_bytes())?;
    file.write_all(&bits_per_sample.to_le_bytes())?;
    file.write_all(b"data")?;
    file.write_all(&0u32.to_le_bytes())?;
    Ok(())
}

fn write_pcm(file: &mut File, pcm: &[u8], data_len: &mut u64) -> Result<(), WavError> {
    let mut remaining = pcm;
    while !remaining.is_empty() {
        let written = match file.write(remaining) {
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            result => result?,
        };
        if written == 0 {
            return Err(std::io::Error::new(
                std::io::ErrorKind::WriteZero,
                "could not append WAV data",
            )
            .into());
        }
        *data_len += written as u64;
        remaining = &remaining[written..];
    }
    Ok(())
}

impl WavData {
    pub fn sample_width(&self) -> usize {
        (self.bits_per_sample / 8) as usize
    }
}

pub fn write_wav(path: impl AsRef<Path>, data: &WavData) -> Result<(), WavError> {
    let mut writer =
        WavStreamWriter::create(path, data.channels, data.sample_rate, data.bits_per_sample)?;
    writer.append(&data.pcm)?;
    writer.finish()
}

pub fn read_wav(path: impl AsRef<Path>) -> Result<WavData, WavError> {
    let mut source = open_wav(path.as_ref())?;
    let mut pcm = vec![0; source.data_len];
    source.file.read_exact(&mut pcm)?;
    if source.bits_per_sample == 8 {
        pcm.iter_mut().for_each(|b| *b ^= 0x80);
    }
    Ok(WavData {
        channels: source.channels,
        sample_rate: source.sample_rate,
        bits_per_sample: source.bits_per_sample,
        pcm,
    })
}

/// A checked PCM WAV file, positioned at the first of its `data_len` sample bytes.
pub(crate) struct WavSource {
    pub(crate) file: File,
    pub(crate) channels: u16,
    pub(crate) sample_rate: u32,
    pub(crate) bits_per_sample: u16,
    pub(crate) data_len: usize,
}

const FORMAT_PCM: u16 = 1;
const FORMAT_EXTENSIBLE: u16 = 0xfffe;

pub(crate) fn open_wav(path: &Path) -> Result<WavSource, WavError> {
    let mut file = File::open(path)?;
    let length = file.metadata()?.len();
    let mut riff = [0; 12];
    if length < 12 {
        return Err(WavError::NotRiff);
    }
    file.read_exact(&mut riff)?;
    if &riff[0..4] != b"RIFF" || &riff[8..12] != b"WAVE" {
        return Err(WavError::NotRiff);
    }
    let (fmt, data) = scan_chunks(&mut file, length)?;
    let (Some((audio_format, channels, sample_rate, bits)), Some((start, size))) = (fmt, data)
    else {
        return Err(WavError::MissingChunk);
    };
    if audio_format != FORMAT_PCM {
        return Err(WavError::NotPcm(audio_format));
    }
    if !supported_width(bits) {
        return Err(WavError::BadWidth(bits));
    }
    file.seek(SeekFrom::Start(start))?;
    Ok(WavSource {
        file,
        channels,
        sample_rate,
        bits_per_sample: bits,
        data_len: usize::try_from(size).map_err(|_| WavError::DataTooLarge)?,
    })
}

type Format = (u16, u16, u32, u16);
/// The parsed `fmt ` chunk, then offset and size of the `data` chunk.
type Chunks = (Option<Format>, Option<(u64, u64)>);

/// The `fmt ` chunk and the place of the `data` chunk; a chunk that runs past the end of
/// the file ends the search.
fn scan_chunks(file: &mut File, length: u64) -> Result<Chunks, WavError> {
    let mut pos = 12u64;
    let mut fmt = None;
    let mut data = None;
    while pos + 8 <= length {
        let mut header = [0; 8];
        file.seek(SeekFrom::Start(pos))?;
        file.read_exact(&mut header)?;
        let size = u64::from(u32::from_le_bytes(header[4..8].try_into().unwrap()));
        pos += 8;
        if pos + size > length {
            break;
        }
        if &header[0..4] == b"fmt " {
            let mut chunk = vec![0; size.min(40) as usize];
            file.read_exact(&mut chunk)?;
            fmt = Some(parse_format(&chunk)?);
        } else if &header[0..4] == b"data" {
            data = Some((pos, size));
        }
        pos += size + size % 2; // pad
    }
    Ok((fmt, data))
}

/// Format tag, channels, rate and width of a `fmt ` chunk. An extensible header
/// reports the tag named by its subformat.
fn parse_format(chunk: &[u8]) -> Result<Format, WavError> {
    if chunk.len() < 16 {
        return Err(WavError::MissingChunk);
    }
    let word = |at: usize| u16::from_le_bytes(chunk[at..at + 2].try_into().unwrap());
    let mut audio_format = word(0);
    if audio_format == FORMAT_EXTENSIBLE && chunk.len() >= 40 {
        audio_format = word(24);
    }
    let sample_rate = u32::from_le_bytes(chunk[4..8].try_into().unwrap());
    Ok((audio_format, word(2), sample_rate, word(14)))
}

#[cfg(all(test, unix))]
mod output_security_tests {
    use super::*;
    #[test]
    fn wav_output_never_follows_a_symlink_or_blocks_on_fifo() {
        let dir = tempfile::tempdir().unwrap();
        let victim = dir.path().join("victim");
        std::fs::write(&victim, b"unchanged").unwrap();
        let link = dir.path().join("output.wav");
        std::os::unix::fs::symlink(&victim, &link).unwrap();
        assert!(WavStreamWriter::create(&link, 2, 44100, 16).is_err());
        assert_eq!(std::fs::read(&victim).unwrap(), b"unchanged");
        std::fs::remove_file(&link).unwrap();
        let name = std::ffi::CString::new(link.as_os_str().as_encoded_bytes()).unwrap();
        // SAFETY: name is a live NUL-terminated filesystem pathname.
        assert_eq!(unsafe { libc::mkfifo(name.as_ptr(), 0o600) }, 0);
        assert!(WavStreamWriter::create(&link, 2, 44100, 16).is_err());
    }
}
