//! Station control and media session facade.
//!
//! The public session API remains here; implementation details are divided by
//! transport, peer, media, backend, and stream responsibilities.

mod audio;
mod audio_receive;
mod backends;
mod capture;
mod client;
mod client_cleanup;
mod client_media;
mod colors;
mod control;
mod device_hints;
mod lifecycle;
mod media;
mod npcap;
mod outcome;
mod peer;
mod picture;
mod preflight;
mod presets;
mod probe;
mod realtime;
mod recording_clock;
mod report;
mod runner;
mod scheduler;
mod sequence;
mod stream;
mod stream_start;
mod stream_support;
mod timing;
mod types;
mod video;
mod video_decode;
mod watchdog;

#[doc(hidden)]
pub use capture::{paced_by_clock, FramePacer, StallClock};
#[doc(hidden)]
pub use colors::session_color_settings;
pub(crate) use control::check_queued_control;
pub(crate) use outcome::is_cancellation;
#[doc(hidden)]
pub use picture::{prepare_picture, Picture};
pub use presets::run_reject_session;
pub(crate) use probe::probe_status;
#[doc(hidden)]
pub use recording_clock::{AudioPace, CaptureLoss, RecordingClock};
#[doc(hidden)]
pub use runner::configure_session_mode;
pub use runner::{run_check_only, run_session};
pub(crate) use types::load_catalog;
#[cfg(any(feature = "gui", test))]
pub(crate) use types::VideoPreviewUpdate;
pub use types::{
    PeerRole, RuntimeActivity, SessionOptions, SessionPhase, SessionResult, SessionRuntimeControl,
    VideoPreview,
};

#[cfg(test)]
mod recovery_tests;
