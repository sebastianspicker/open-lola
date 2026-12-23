//! What the network monitor keeps per stream: arrival order, jitter and rates.

use crate::protocol::serial_u32_is_newer;
use std::time::{Duration, Instant};

/// Sequence numbers behind the newest that are still remembered.
const HISTORY: u32 = 128;
/// Rates are counted in quarter seconds and reported over the last eight.
const SLOT: Duration = Duration::from_millis(250);
const SLOTS: u64 = 8;

/// Where a sequence number stands against those already seen.
pub(super) enum Order {
    First,
    /// Newer than every earlier one, `steps` after the newest of them.
    Next {
        steps: u32,
    },
    /// Older and not seen before.
    Late,
    /// Too far behind to tell.
    TooOld,
    /// Seen before.
    Copy,
}

#[derive(Debug, Clone, Copy, Default)]
pub(super) struct StreamTrack {
    newest: Option<u32>,
    /// Bit `k` is set once `newest - k` has arrived.
    seen: u128,
    last_arrival: Option<Instant>,
    pub(super) jitter_ms: f64,
    /// Gaps already explained by discards on this side.
    pub(super) excused: u32,
    pub(super) sent: RateWindow,
    pub(super) received: RateWindow,
}

impl StreamTrack {
    pub(super) fn order(&mut self, sequence: u32) -> Order {
        let Some(newest) = self.newest else {
            self.newest = Some(sequence);
            self.seen = 1;
            return Order::First;
        };
        if serial_u32_is_newer(sequence, newest) {
            let steps = sequence.wrapping_sub(newest);
            self.seen = self.seen.checked_shl(steps).unwrap_or(0) | 1;
            self.newest = Some(sequence);
            return Order::Next { steps };
        }
        let behind = newest.wrapping_sub(sequence);
        if behind >= HISTORY {
            return Order::TooOld;
        }
        if self.seen & (1 << behind) != 0 {
            return Order::Copy;
        }
        self.seen |= 1 << behind;
        Order::Late
    }

    /// How many of `missing` sequence numbers the network lost.
    pub(super) fn excuse(&mut self, missing: u32) -> u32 {
        let explained = missing.min(self.excused);
        self.excused -= explained;
        missing - explained
    }

    /// RFC 3550 interarrival jitter against the nominal period.
    pub(super) fn time_arrival(&mut self, steps: u32, at: Instant, period_ms: f64) {
        let previous = self.last_arrival.replace(at);
        let Some(previous) = previous.filter(|_| period_ms > 0.0) else {
            return;
        };
        let spacing = at.saturating_duration_since(previous).as_secs_f64() * 1000.0;
        let deviation = (spacing - f64::from(steps) * period_ms).abs();
        self.jitter_ms += (deviation - self.jitter_ms) / 16.0;
    }

    pub(super) fn restart(&mut self) {
        self.newest = None;
        self.last_arrival = None;
        self.excused = 0;
    }
}

/// Events per quarter second over the last two seconds, without allocating.
#[derive(Debug, Clone, Copy, Default)]
pub(super) struct RateWindow {
    /// The quarter second each entry counts, and its events.
    slots: [(u64, u32); SLOTS as usize],
}

impl RateWindow {
    /// `age` is the time since the monitor started.
    pub(super) fn note(&mut self, age: Duration) {
        let now = slot(age);
        let entry = &mut self.slots[(now % SLOTS) as usize];
        if entry.0 != now {
            *entry = (now, 0);
        }
        entry.1 = entry.1.saturating_add(1);
    }

    pub(super) fn per_second(&self, age: Duration) -> f64 {
        let now = slot(age);
        let events: u64 = self
            .slots
            .iter()
            .filter(|(counted, _)| counted + SLOTS > now)
            .map(|(_, events)| u64::from(*events))
            .sum();
        let start = SLOT * u32::try_from(now.saturating_sub(SLOTS - 1)).unwrap_or(u32::MAX);
        events as f64 / age.saturating_sub(start).max(SLOT).as_secs_f64()
    }
}

fn slot(age: Duration) -> u64 {
    (age.as_millis() / SLOT.as_millis()) as u64
}
