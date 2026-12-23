//! Software duplex audio: synthetic PCM tones for CI / no-hardware path.

/// Manual §4.12: 689 Hz / 750 Hz at −12 dBFS (linear ≈ 10^(-12/20) ≈ 0.251).
pub const TEST_TONE_HZ_PRIMARY: f64 = 689.0;
pub const TEST_TONE_HZ_SECONDARY: f64 = 750.0;
pub const TEST_TONE_AMPLITUDE: f64 = 0.251188643150958; // 10^(-12/20)

/// Generate interleaved signed little-endian PCM tone (8/16/24/32 bits; other values give 16).
pub fn generate_pcm_tone(
    channels: u16,
    sample_rate: u32,
    bits_per_sample: u16,
    n_samples: u32,
    frequency_hz: f64,
    amplitude: f64,
    phase_offset_samples: u32,
) -> Vec<u8> {
    let n = n_samples.max(1) as usize;
    let ch = channels.max(1) as usize;
    let sr = sample_rate.max(1) as f64;
    let amp = amplitude.clamp(0.0, 1.0);
    let freq = frequency_hz.max(1.0);
    let bytes_per_sample = if matches!(bits_per_sample, 8 | 24 | 32) {
        bits_per_sample as usize / 8
    } else {
        2
    };
    let mut out = Vec::with_capacity(n * ch * bytes_per_sample);
    for i in 0..n {
        let t = (phase_offset_samples as f64 + i as f64) / sr;
        let sample = (t * freq * std::f64::consts::TAU).sin() * amp;
        push_frame(&mut out, sample, bits_per_sample, ch);
    }
    out
}

/// One frame with `sample` on every channel, as signed little-endian PCM matching
/// the PortAudio/ALSA device formats.
fn push_frame(out: &mut Vec<u8>, sample: f64, bits_per_sample: u16, channels: usize) {
    let (bytes, width) = match bits_per_sample {
        24 => (((sample * 8_388_607.0).round() as i32).to_le_bytes(), 3),
        32 => (((sample * 2_147_483_647.0).round() as i32).to_le_bytes(), 4),
        8 => ([(sample * 127.0).round() as i8 as u8, 0, 0, 0], 1),
        _ => {
            let [lo, hi] =
                ((sample * 32767.0).round().clamp(-32768.0, 32767.0) as i16).to_le_bytes();
            ([lo, hi, 0, 0], 2)
        }
    };
    for _ in 0..channels {
        out.extend_from_slice(&bytes[..width]);
    }
}

/// The test signal's frequency in the given second: 689 and 750 Hz take turns.
pub fn test_tone_frequency(second: u64) -> f64 {
    if second.is_multiple_of(2) {
        TEST_TONE_HZ_PRIMARY
    } else {
        TEST_TONE_HZ_SECONDARY
    }
}

/// Replaces `out` with the test signal from `first_sample` on. Each second holds
/// whole cycles of its tone, so the phase runs on unbroken across the changes.
pub fn test_tone_pcm_into(
    out: &mut Vec<u8>,
    channels: u16,
    sample_rate: u32,
    bits_per_sample: u16,
    first_sample: u64,
    n_samples: u32,
) {
    let rate = u64::from(sample_rate.max(1));
    out.clear();
    for position in first_sample..first_sample + u64::from(n_samples.max(1)) {
        let t = (position % rate) as f64 / rate as f64;
        let angle = t * test_tone_frequency(position / rate) * std::f64::consts::TAU;
        push_frame(
            out,
            angle.sin() * TEST_TONE_AMPLITUDE,
            bits_per_sample,
            usize::from(channels.max(1)),
        );
    }
}
#[derive(Debug, Clone)]
pub struct SoftwareAudio {
    pub sample_rate: u32,
    pub channels: u16,
    pub bits_per_sample: u16,
    pub buffer_samples: u32,
    frame: u64,
}

impl Default for SoftwareAudio {
    fn default() -> Self {
        Self {
            sample_rate: 48000,
            channels: 2,
            bits_per_sample: 16,
            buffer_samples: 64,
            frame: 0,
        }
    }
}

impl SoftwareAudio {
    pub fn open(
        &mut self,
        sample_rate: u32,
        channels: u16,
        bits_per_sample: u16,
        buffer_samples: u32,
    ) {
        self.sample_rate = sample_rate;
        self.channels = channels;
        self.bits_per_sample = bits_per_sample;
        self.buffer_samples = buffer_samples.max(1);
    }

    pub fn start(&mut self) {
        self.frame = 0;
    }

    pub fn stop(&mut self) {}

    /// Caller-buffered capture used by the session loop.
    pub fn read_pcm_into(&mut self, out: &mut Vec<u8>) {
        let n = self.buffer_samples as usize;
        let ch = self.channels as usize;
        out.clear();
        let bytes_per_sample = match self.bits_per_sample {
            8 | 24 | 32 => self.bits_per_sample as usize / 8,
            _ => 2,
        };
        out.reserve(n * ch * bytes_per_sample);
        for i in 0..n {
            let t = (self.frame + i as u64) as f64 / f64::from(self.sample_rate.max(1));
            let sample = (t * 440.0 * std::f64::consts::TAU).sin() * 0.5;
            for c in 0..ch {
                // Distinct per-channel level so channel routing stays visible.
                let v = sample * (c as f64 + 1.0);
                let bytes = match self.bits_per_sample {
                    8 => [((v * 127.0).clamp(-128.0, 127.0) as i8) as u8, 0, 0, 0],
                    24 => ((v * 8_388_607.0).clamp(-8_388_608.0, 8_388_607.0) as i32).to_le_bytes(),
                    32 => ((v * 2_147_483_647.0) as i32).to_le_bytes(),
                    _ => {
                        let [lo, hi] =
                            ((v * 32767.0).clamp(-32768.0, 32767.0) as i16).to_le_bytes();
                        [lo, hi, 0, 0]
                    }
                };
                out.extend_from_slice(&bytes[..bytes_per_sample]);
            }
        }
        self.frame = self.frame.wrapping_add(u64::from(self.buffer_samples));
    }
}
