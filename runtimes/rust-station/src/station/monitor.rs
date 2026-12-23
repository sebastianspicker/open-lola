//! Network monitor counters for station media send/recv/drop/FPS stats.

mod streams;

use crate::net::MediaKind;
use serde_json::{json, Value};
use std::str::FromStr;
use std::time::Instant;
use streams::{Order, StreamTrack};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StreamDirection {
    Transmit,
    Receive,
}

impl FromStr for StreamDirection {
    type Err = &'static str;

    fn from_str(value: &str) -> Result<Self, Self::Err> {
        match value.trim().to_ascii_lowercase().as_str() {
            "tx" | "out" | "outbound" | "send" => Ok(Self::Transmit),
            "rx" | "in" | "inbound" | "receive" => Ok(Self::Receive),
            _ => Err("direction must be tx or rx"),
        }
    }
}

/// Track media frame counters for network monitoring (FPS/drops UI, reports).
#[derive(Debug, Clone)]
pub struct NetworkMonitor {
    pub frames_sent: u32,
    pub frames_received: u32,
    pub video_sent: u32,
    pub video_received: u32,
    pub audio_sent: u32,
    pub audio_received: u32,
    /// Network loss: `lost` plus `late`, each packet in one of them.
    pub drops: u32,
    /// Sequence numbers that never arrived.
    pub lost: u32,
    /// Arrived after a newer one had been taken, and were not used.
    pub late: u32,
    /// Audio blocks this side could not hand to the network.
    pub send_failures: u32,
    /// Received media discarded here: unusable, or displaced from a full queue.
    pub local_discards: u32,
    pub reordered: u32,
    pub rtt_ms: f64,
    /// Arrival jitter (RFC 3550) of audio, or of video when no audio arrives.
    pub jitter_ms: f64,
    pub tx_video_enabled: bool,
    pub tx_audio_enabled: bool,
    pub rx_video_enabled: bool,
    pub rx_audio_enabled: bool,
    pub local_fps_settings: f64,
    pub remote_fps_settings: f64,
    /// Nominal time between two audio blocks.
    pub audio_period_ms: f64,
    pub realigned_buffers: u32,
    t0: Instant,
    audio: StreamTrack,
    video: StreamTrack,
}

impl Default for NetworkMonitor {
    fn default() -> Self {
        Self::new()
    }
}

impl NetworkMonitor {
    pub fn new() -> Self {
        Self {
            frames_sent: 0,
            frames_received: 0,
            video_sent: 0,
            video_received: 0,
            audio_sent: 0,
            audio_received: 0,
            drops: 0,
            lost: 0,
            late: 0,
            send_failures: 0,
            local_discards: 0,
            reordered: 0,
            rtt_ms: 0.0,
            jitter_ms: 0.0,
            tx_video_enabled: true,
            tx_audio_enabled: true,
            rx_video_enabled: true,
            rx_audio_enabled: true,
            local_fps_settings: 0.0,
            remote_fps_settings: 0.0,
            audio_period_ms: 0.0,
            realigned_buffers: 0,
            t0: Instant::now(),
            audio: StreamTrack::default(),
            video: StreamTrack::default(),
        }
    }

    fn track(&mut self, kind: MediaKind) -> &mut StreamTrack {
        match kind {
            MediaKind::Audio => &mut self.audio,
            MediaKind::Video => &mut self.video,
        }
    }

    /// Nominal milliseconds between two units of a stream; 0 while unknown.
    fn period_ms(&self, kind: MediaKind) -> f64 {
        match kind {
            MediaKind::Audio => self.audio_period_ms,
            MediaKind::Video => {
                let fps = if self.remote_fps_settings > 0.0 {
                    self.remote_fps_settings
                } else {
                    self.local_fps_settings
                };
                if fps > 0.0 {
                    1000.0 / fps
                } else {
                    0.0
                }
            }
        }
    }

    pub fn set_stream_enabled(
        &mut self,
        direction: StreamDirection,
        kind: MediaKind,
        enabled: bool,
    ) {
        match (direction, kind) {
            (StreamDirection::Transmit, MediaKind::Audio) => self.tx_audio_enabled = enabled,
            (StreamDirection::Transmit, MediaKind::Video) => self.tx_video_enabled = enabled,
            (StreamDirection::Receive, MediaKind::Audio) => self.rx_audio_enabled = enabled,
            (StreamDirection::Receive, MediaKind::Video) => self.rx_video_enabled = enabled,
        }
    }

    pub fn is_stream_enabled(&self, direction: StreamDirection, kind: MediaKind) -> bool {
        match (direction, kind) {
            (StreamDirection::Transmit, MediaKind::Audio) => self.tx_audio_enabled,
            (StreamDirection::Transmit, MediaKind::Video) => self.tx_video_enabled,
            (StreamDirection::Receive, MediaKind::Audio) => self.rx_audio_enabled,
            (StreamDirection::Receive, MediaKind::Video) => self.rx_video_enabled,
        }
    }

    pub fn note_send(&mut self, kind: MediaKind) {
        self.note_send_at(kind, Instant::now());
    }

    #[doc(hidden)]
    pub fn note_send_at(&mut self, kind: MediaKind, at: Instant) {
        if !self.is_stream_enabled(StreamDirection::Transmit, kind) {
            return;
        }
        self.frames_sent += 1;
        match kind {
            MediaKind::Audio => self.audio_sent += 1,
            MediaKind::Video => self.video_sent += 1,
        }
        let age = at.saturating_duration_since(self.t0);
        self.track(kind).sent.note(age);
    }

    pub fn note_recv(&mut self, kind: MediaKind, seq: Option<u32>) {
        self.note_recv_at(kind, seq, Instant::now());
    }

    #[doc(hidden)]
    pub fn note_recv_at(&mut self, kind: MediaKind, seq: Option<u32>, at: Instant) {
        if !self.is_stream_enabled(StreamDirection::Receive, kind) {
            return;
        }
        self.frames_received += 1;
        match kind {
            MediaKind::Audio => self.audio_received += 1,
            MediaKind::Video => self.video_received += 1,
        }
        let age = at.saturating_duration_since(self.t0);
        let period_ms = self.period_ms(kind);
        let track = self.track(kind);
        track.received.note(age);
        if let Some(sequence) = seq {
            match track.order(sequence) {
                Order::Next { steps } => {
                    let missing = track.excuse(steps - 1);
                    track.time_arrival(steps, at, period_ms);
                    self.lost = self.lost.saturating_add(missing);
                }
                // Taken after all, so it was not lost.
                Order::Late => {
                    self.lost = self.lost.saturating_sub(1);
                    self.reordered = self.reordered.saturating_add(1);
                }
                Order::TooOld => self.reordered = self.reordered.saturating_add(1),
                Order::First => track.time_arrival(0, at, period_ms),
                Order::Copy => {}
            }
        }
        self.drops = self.lost.saturating_add(self.late);
        self.jitter_ms = if self.audio_received > 0 {
            self.audio.jitter_ms
        } else {
            self.video.jitter_ms
        };
    }

    /// A packet refused because a newer one was already taken: late, unless it
    /// is a copy or too old to tell.
    pub fn note_refused(&mut self, kind: MediaKind, sequence: u32) {
        if !self.is_stream_enabled(StreamDirection::Receive, kind) {
            return;
        }
        match self.track(kind).order(sequence) {
            Order::Late => {
                self.lost = self.lost.saturating_sub(1);
                self.late = self.late.saturating_add(1);
                self.reordered = self.reordered.saturating_add(1);
            }
            Order::TooOld => self.reordered = self.reordered.saturating_add(1),
            Order::First | Order::Next { .. } | Order::Copy => {}
        }
        self.drops = self.lost.saturating_add(self.late);
    }

    /// Forgets the last sequence after a confirmed sender restart so the new
    /// numbering is not counted as reordering.
    pub fn note_sequence_restart(&mut self, kind: MediaKind) {
        self.track(kind).restart();
    }

    pub fn note_rtt(&mut self, rtt_ms: f64) {
        self.rtt_ms = rtt_ms;
    }

    pub fn note_send_failure(&mut self) {
        self.send_failures = self.send_failures.saturating_add(1);
    }

    pub fn note_local_discard(&mut self, n: u32) {
        self.local_discards = self.local_discards.saturating_add(n);
    }

    /// Whole video frames dropped here before their sequence was noted; the gap
    /// they leave is not network loss.
    pub fn note_skipped_video(&mut self, n: u32) {
        self.note_local_discard(n);
        self.video.excused = self.video.excused.saturating_add(n);
    }

    /// Jitter class string for reports (stable buckets).
    pub fn jitter_class(&self) -> &'static str {
        if self.jitter_ms < 5.0 {
            "excellent"
        } else if self.jitter_ms < 20.0 {
            "good"
        } else if self.jitter_ms < 50.0 {
            "fair"
        } else {
            "poor"
        }
    }

    pub fn to_report(&self) -> Value {
        self.to_report_at(Instant::now())
    }

    /// The report with the rates of the last two seconds before `at`.
    #[doc(hidden)]
    pub fn to_report_at(&self, at: Instant) -> Value {
        let age = at.saturating_duration_since(self.t0);
        json!({
            "frames_sent": self.frames_sent,
            "frames_received": self.frames_received,
            "video_sent": self.video_sent,
            "video_received": self.video_received,
            "audio_sent": self.audio_sent,
            "audio_received": self.audio_received,
            "drops": self.drops,
            "lost": self.lost,
            "late": self.late,
            "send_failures": self.send_failures,
            "local_discards": self.local_discards,
            "reordered": self.reordered,
            "rtt_ms": self.rtt_ms,
            "jitter_ms": self.jitter_ms,
            "jitter_class": self.jitter_class(),
            "video_fps": self.video.received.per_second(age),
            "audio_fps": self.audio.received.per_second(age),
            "video_sent_fps": self.video.sent.per_second(age),
            "audio_sent_fps": self.audio.sent.per_second(age),
            "tx_video_enabled": self.tx_video_enabled,
            "tx_audio_enabled": self.tx_audio_enabled,
            "rx_video_enabled": self.rx_video_enabled,
            "rx_audio_enabled": self.rx_audio_enabled,
            "local_fps_settings": self.local_fps_settings,
            "remote_fps_settings": self.remote_fps_settings,
            "realigned_buffers": self.realigned_buffers,
        })
    }

    /// Integer-oriented map used by SessionResult.network_monitor in Python.
    pub fn to_int_map(&self) -> std::collections::BTreeMap<String, i64> {
        let report = self.to_report();
        [
            "frames_sent",
            "frames_received",
            "video_sent",
            "video_received",
            "audio_sent",
            "audio_received",
            "drops",
            "lost",
            "late",
            "send_failures",
            "local_discards",
            "reordered",
            "rtt_ms",
            "jitter_ms",
            "video_fps",
            "audio_fps",
            "video_sent_fps",
            "audio_sent_fps",
        ]
        .into_iter()
        .map(|key| {
            let value = report[key].as_f64().unwrap_or(0.0).round() as i64;
            (key.to_string(), value)
        })
        .collect()
    }
}
