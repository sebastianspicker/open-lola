//! Ring sizes, backlog trimming and stall limits of the ALSA streams, kept
//! apart from the native calls.

use std::time::{Duration, Instant};

/// Whole capture blocks above which the backlog is trimmed to one.
const BACKLOG_TRIM_ABOVE: usize = 2;
/// An output that accepts no frame for this long ends the session.
const WRITE_STALL_LIMIT: Duration = Duration::from_secs(1);

/// Ring size to ask for: capture 8 periods and at least 20 ms, playback 4
/// periods and at least 10 ms.
#[doc(hidden)]
pub fn ring_target_frames(sample_rate: u32, period: u32, capture: bool) -> u64 {
    let (periods, millis) = if capture { (8, 20) } else { (4, 10) };
    (u64::from(period) * periods).max((u64::from(sample_rate) * millis).div_ceil(1_000))
}

/// A granted ring of any size is usable if it holds two periods.
#[doc(hidden)]
pub fn ring_is_usable(granted_frames: u64, period: u32) -> bool {
    granted_frames >= u64::from(period) * 2
}

/// Whole blocks to discard so that one stays of `available_frames`.
#[doc(hidden)]
pub fn backlog_blocks_to_drop(available_frames: usize, period: usize) -> usize {
    match available_frames.checked_div(period) {
        Some(blocks) if blocks > BACKLOG_TRIM_ABOVE => blocks - 1,
        _ => 0,
    }
}

/// How long the output has accepted nothing.
#[doc(hidden)]
#[derive(Debug, Default)]
pub struct WriteStall {
    since: Option<Instant>,
}

impl WriteStall {
    /// Records one block write that began at `began`; whether the output has
    /// now made no progress for the stall limit.
    pub fn is_fatal(
        &mut self,
        written_frames: usize,
        timed_out: bool,
        began: Instant,
        now: Instant,
    ) -> bool {
        if written_frames > 0 || !timed_out {
            self.since = None;
            return false;
        }
        now.saturating_duration_since(*self.since.get_or_insert(began)) >= WRITE_STALL_LIMIT
    }
}
