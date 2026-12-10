//! Ready-made session configurations: expected rejection and the default demo run.

use super::runner::run_session;
use super::{SessionOptions, SessionResult};
use crate::config::StationSettings;

pub fn run_reject_session(settings: StationSettings, timeout: f64) -> SessionResult {
    let mut options = SessionOptions::demo();
    options.expected_rejection = true;
    options.peer_reject = true;
    options.control_extras = false;
    options.stream_frames = 1;
    run_session(settings, timeout, options)
}
