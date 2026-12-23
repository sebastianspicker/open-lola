//! Latency requests, ring sizes and the initialise/terminate bookkeeping of
//! PortAudio, kept apart from the native calls.

/// Most blocks one callback ring holds.
pub(super) const MAX_RING_BLOCKS: usize = 64;
/// Blocks a ring holds beyond the granted latency.
const RING_MARGIN_BLOCKS: usize = 4;

/// Latency to suggest for both directions: one buffer. PortAudio keeps the
/// driver's minimum.
#[doc(hidden)]
pub fn suggested_latency_seconds(frames_per_buffer: u32, sample_rate: u32) -> f64 {
    f64::from(frames_per_buffer) / f64::from(sample_rate.max(1))
}

/// Ring size for the latency the driver granted, at least `minimum` blocks.
#[doc(hidden)]
pub fn ring_blocks_for_latency(
    latency_seconds: Option<f64>,
    frames_per_buffer: u32,
    sample_rate: u32,
    minimum: usize,
) -> usize {
    latency_blocks(latency_seconds, frames_per_buffer, sample_rate).map_or(minimum, |blocks| {
        blocks
            .saturating_add(RING_MARGIN_BLOCKS)
            .min(MAX_RING_BLOCKS)
            .max(minimum)
    })
}

fn latency_blocks(
    latency_seconds: Option<f64>,
    frames_per_buffer: u32,
    sample_rate: u32,
) -> Option<usize> {
    let latency = latency_seconds.filter(|latency| *latency > 0.0)?;
    // Whole frames first, so that rounding noise does not add a block.
    let frames = (latency * f64::from(sample_rate)).round() as usize;
    Some(frames.div_ceil(frames_per_buffer.max(1) as usize))
}

/// When waiting capture is backlog, so that a stalled session thread does not
/// add its stall to the latency.
#[doc(hidden)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CaptureBacklogLimit {
    /// Queued blocks above which the oldest are dropped.
    pub above: usize,
    /// Blocks that stay.
    pub keep: usize,
}

/// A driver whose buffer is longer than a block delivers several blocks at once.
/// Its input latency covers that buffer, so that many blocks are not backlog.
#[doc(hidden)]
pub fn capture_backlog_limit(
    latency_seconds: Option<f64>,
    frames_per_buffer: u32,
    sample_rate: u32,
) -> CaptureBacklogLimit {
    let keep = latency_blocks(latency_seconds, frames_per_buffer, sample_rate)
        .unwrap_or(1)
        .max(1);
    CaptureBacklogLimit {
        above: keep.saturating_add(1),
        keep,
    }
}

/// Whether PortAudio is initialised, how many streams use it and why the last
/// start failed. Every successful initialise is followed by at most one
/// terminate before the next initialise.
#[doc(hidden)]
#[derive(Debug, Default)]
pub struct PaLifecycle {
    initialized: bool,
    open_streams: usize,
    failure: Option<String>,
}

impl PaLifecycle {
    pub fn initialized(&self) -> bool {
        self.initialized
    }

    /// Initialises once; a failure is reported again until `retry`.
    pub fn ensure(
        &mut self,
        initialize: impl FnOnce() -> Result<(), String>,
    ) -> Result<(), String> {
        if let Some(failure) = &self.failure {
            return Err(failure.clone());
        }
        if !self.initialized {
            if let Err(failure) = initialize() {
                self.failure = Some(failure.clone());
                return Err(failure);
            }
            self.initialized = true;
        }
        Ok(())
    }

    /// Forgets a cached failure.
    pub fn retry(&mut self) {
        self.failure = None;
    }

    /// Starts over so that PortAudio lists the devices present now. An open
    /// stream keeps the present initialisation.
    pub fn refresh(
        &mut self,
        terminate: impl FnOnce(),
        initialize: impl FnOnce() -> Result<(), String>,
    ) -> Result<(), String> {
        self.retry();
        if self.initialized && self.open_streams == 0 {
            terminate();
            self.initialized = false;
        }
        self.ensure(initialize)
    }

    pub fn stream_opened(&mut self) {
        self.open_streams += 1;
    }

    pub fn stream_closed(&mut self) {
        self.open_streams = self.open_streams.saturating_sub(1);
    }
}
