//! Where a recorded audio block belongs on the time line of a session, so that
//! only audio that is really missing becomes silence in the recording.

use super::backends::SessionAudioBackend;
use std::time::{Duration, Instant};

/// What the capture device lost since it was opened, and what it still holds.
#[doc(hidden)]
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct CaptureLoss {
    /// Blocks dropped from the device queue.
    pub blocks: u64,
    /// Overruns and reads without a block, whose length the device does not tell.
    pub interruptions: u64,
    /// Whole blocks that wait and will still be delivered.
    pub waiting: usize,
}

/// What paced one audio service.
#[doc(hidden)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AudioPace {
    /// The session's own clock: a skipped deadline is a missing block.
    Clock,
    /// The capture device. It keeps blocks the session is late for, so a skipped
    /// deadline says nothing; only its losses do.
    Device { delivered: bool, loss: CaptureLoss },
}

/// Counts audio blocks, the missing ones included.
#[doc(hidden)]
#[derive(Debug)]
pub struct RecordingClock {
    period: Duration,
    /// Position of the last block; `None` before the first.
    position: Option<u64>,
    skipped: u64,
    counted_skipped: u64,
    counted_loss: CaptureLoss,
    last_delivery: Option<Instant>,
}

impl RecordingClock {
    pub fn new(period: Duration) -> Self {
        Self {
            period: period.max(Duration::from_micros(1)),
            position: None,
            skipped: 0,
            counted_skipped: 0,
            counted_loss: CaptureLoss::default(),
            last_delivery: None,
        }
    }

    /// Notes how many deadlines the session's clock has skipped so far.
    pub fn note_skipped_deadlines(&mut self, total: u64) {
        self.skipped = total;
    }

    /// The position of the blocks of this service.
    pub fn advance(&mut self, now: Instant, pace: AudioPace) -> u64 {
        let skipped = self.skipped.saturating_sub(self.counted_skipped);
        self.counted_skipped = self.skipped;
        let missing = match pace {
            AudioPace::Clock => {
                self.last_delivery = None;
                skipped
            }
            // The device is late, not empty: the block follows and takes the next position.
            AudioPace::Device {
                delivered: false, ..
            } => return self.position.unwrap_or(0),
            AudioPace::Device {
                delivered: true,
                loss,
            } => {
                let missing = self.lost_by_device(now, loss);
                self.counted_loss = loss;
                self.last_delivery = Some(now);
                missing
            }
        };
        let position = self.position.map_or(0, |last| last + 1 + missing);
        self.position = Some(position);
        position
    }

    fn lost_by_device(&self, now: Instant, loss: CaptureLoss) -> u64 {
        let blocks = loss.blocks.saturating_sub(self.counted_loss.blocks);
        let Some(last) = self
            .last_delivery
            .filter(|_| loss.interruptions != self.counted_loss.interruptions)
        else {
            return blocks;
        };
        // Of the time since the last block, this block and the waiting ones are accounted for.
        let elapsed = now.saturating_duration_since(last).as_nanos() + self.period.as_nanos() / 2;
        let periods = u64::try_from(elapsed / self.period.as_nanos()).unwrap_or(u64::MAX);
        blocks.max(periods.saturating_sub(1 + loss.waiting as u64))
    }
}

impl SessionAudioBackend {
    /// The block of the last `read_pcm`; empty when the device had none in time.
    pub(super) fn captured_pcm(&self) -> &[u8] {
        match self {
            Self::Inactive => &[],
            Self::Alsa { capture, .. }
            | Self::Diagnostic { capture, .. }
            | Self::PortAudio { capture, .. } => capture,
        }
    }

    /// What paced the read that just returned, or did not return, a block.
    pub(super) fn capture_pace(&self, delivered: bool) -> AudioPace {
        let Some(waiting) = self.capture_blocks_ready() else {
            return AudioPace::Clock;
        };
        let (overflowed, overruns) = match self {
            Self::PortAudio { audio, .. } => {
                let stats = audio.callback_stats();
                (
                    stats.capture_overflow_blocks,
                    stats.portaudio_input_overflow_callbacks,
                )
            }
            _ => (0, self.xruns().unwrap_or(0)),
        };
        AudioPace::Device {
            delivered,
            loss: CaptureLoss {
                blocks: self.capture_backlog_drops() + overflowed,
                interruptions: overruns + self.capture_timeouts(),
                waiting,
            },
        }
    }
}
