//! Explicit operator-facing connect/listen command mapping.

use super::interrupt::{self, CancelWatcher};
use super::notices;
use super::report;
use super::{Cli, CliAudioBackend, CliVideoBackend, Commands};
#[cfg(test)]
use crate::config::default_settings;
use crate::config::StationSettings;
use crate::station::{
    run_session, SessionConfig, SessionHandle, SessionOptions, SessionResult, SessionRuntime,
    SessionRuntimeControl,
};
use clap::{Args, Parser, ValueEnum};
use std::path::PathBuf;
use std::time::{Duration, Instant};

mod session_flags;
pub(super) use session_flags::apply_control_dialect;
use session_flags::prepare_session;
#[cfg(test)]
use session_flags::{apply_operator_overrides, load_operator_settings, session_options};

#[derive(Clone, Copy, Debug, ValueEnum)]
pub enum CliPeerMode {
    Loopback,
    Remote,
    Listen,
}

impl CliPeerMode {
    pub(super) const fn as_str(self) -> &'static str {
        match self {
            Self::Loopback => "loopback",
            Self::Remote => "remote",
            Self::Listen => "listen",
        }
    }
}

const INTERRUPT_POLL: Duration = Duration::from_millis(50);
const PROGRESS_INTERVAL: Duration = Duration::from_secs(5);

/// Shared operator controls for a direct LoLa initiator or responder.
#[derive(Args, Debug, Clone)]
pub struct OperatorSessionArgs {
    #[arg(long)]
    local_ip: Option<String>,
    #[arg(long)]
    bind_ip: Option<String>,
    #[arg(long)]
    sid: Option<i64>,
    #[arg(long)]
    input_device: Option<String>,
    #[arg(long)]
    output_device: Option<String>,
    #[arg(long)]
    video_device: Option<String>,
    #[arg(long)]
    pixel_format: Option<String>,
    #[arg(long)]
    sr: Option<u32>,
    #[arg(long)]
    bps: Option<u16>,
    #[arg(long)]
    channels: Option<u16>,
    #[arg(long)]
    audio_frames_per_callback: Option<u32>,
    /// With XIMEA, --width, --height and --bpp pick the catalog mode of the
    /// configured camera that has them.
    #[arg(long)]
    width: Option<u32>,
    #[arg(long)]
    height: Option<u32>,
    /// Frame rate to run at; a XIMEA mode runs at its maximum unless given.
    #[arg(long)]
    fps: Option<u32>,
    /// Bits per pixel, 8 or 24.
    #[arg(long)]
    bpp: Option<u32>,
    /// XIMEA camera catalog mode to run; combines with --fps only.
    #[arg(long, conflicts_with_all = ["width", "height", "bpp"])]
    camera_mode_id: Option<String>,
    #[arg(long)]
    bayer: Option<u32>,
    #[arg(long, value_parser=clap::value_parser!(u8).range(0..=1))]
    compression: Option<u8>,
    /// send and both replace the outgoing audio and video with the test signal;
    /// receive changes nothing on this side.
    #[arg(long, value_parser=["none", "send", "receive", "both"], default_value="none")]
    test_signal_mode: String,
    /// Video packet size in bytes; Npcap takes at most 1472.
    #[arg(long)]
    packet_size: Option<u32>,
    #[arg(long)]
    control_dialect: Option<String>,
    /// Seconds allowed for negotiation only; it does not limit the stream (use
    /// --frames or --duration for that).
    #[arg(long, default_value_t = 5.0)]
    timeout: f64,
    /// End after this many frames per direction. Without --frames, --duration
    /// or --continuous the session runs until Ctrl-C or the peer's DISCONNECT.
    #[arg(long)]
    frames: Option<u32>,
    #[arg(long)]
    duration: Option<f64>,
    /// Keep one negotiated lifecycle active until Ctrl-C or the peer's
    /// DISCONNECT. With --duration it is stopped after that interval.
    #[arg(long)]
    continuous: bool,
    /// Record the session's audio and video under this directory.
    #[arg(long)]
    record: Option<PathBuf>,
    /// Also write the result JSON to this file.
    #[arg(long)]
    report: Option<PathBuf>,
    #[arg(long)]
    settings: Option<PathBuf>,
    /// Open-Lola JSON session or documented recoverable LastSsn `.ssn` input.
    #[arg(long)]
    session: Option<PathBuf>,
    #[arg(long)]
    camera_backend: Option<CliVideoBackend>,
    #[arg(long)]
    audio_backend: Option<CliAudioBackend>,
    /// Ask the peer for bounce-back, its audio test signal and a test chat (for
    /// interoperability tests). Off by default.
    #[arg(long, conflicts_with = "no_extras")]
    extras: bool,
    /// Send no control extras. This is the default.
    #[arg(long)]
    no_extras: bool,
    /// Receive streams only; disables both transmit streams.
    #[arg(long, alias = "rx")]
    receive_only: bool,
    #[arg(long)]
    audio_only: bool,
    /// When any per-stream flag is supplied, only the named streams are enabled.
    #[arg(long)]
    tx_audio: bool,
    #[arg(long)]
    rx_audio: bool,
    #[arg(long)]
    tx_video: bool,
    #[arg(long)]
    rx_video: bool,
}

pub(super) fn run_operator_command(
    remote_ip: Option<String>,
    peer_mode: &str,
    args: OperatorSessionArgs,
) -> i32 {
    let (settings, mut options) = match prepare_session(remote_ip, peer_mode, &args) {
        Ok(session) => session,
        Err((code, error)) => {
            eprintln!("{error}");
            return code;
        }
    };
    if let Some(notice) = notices::synthetic_media_notice(
        report::command_name(peer_mode),
        settings.audio.backend,
        settings.video.backend,
    ) {
        eprintln!("{notice}");
    }
    interrupt::install();
    let until_stopped = args.frames.is_none() && args.duration.is_none();
    let result = if args.continuous || until_stopped {
        if peer_mode == "listen" && args.duration.is_none() {
            eprintln!("listen: waiting for a peer without a time limit; stop with Ctrl-C");
        }
        run_continuous(settings, args.timeout, args.duration, options)
    } else {
        let control = SessionRuntimeControl::default();
        options.runtime_control = Some(control.clone());
        let _watcher = CancelWatcher::spawn(control, interrupt::interrupted);
        run_session(settings, args.timeout, options)
    };
    report::finish_run(
        report::command_name(peer_mode),
        result,
        args.report.as_deref(),
    )
}

/// The settings and options `connect` or `listen` would run with, without running them.
#[doc(hidden)]
pub fn prepare_operator_session(
    argv: &[&str],
) -> Result<(StationSettings, SessionOptions), String> {
    let cli = Cli::try_parse_from(argv).map_err(|error| error.to_string())?;
    let (remote_ip, peer_mode, args) = match cli.cmd {
        Some(Commands::Connect { remote_ip, options }) => (Some(remote_ip), "remote", options),
        Some(Commands::Listen { remote_ip, options }) => (remote_ip, "listen", options),
        _ => return Err("expected connect or listen".into()),
    };
    prepare_session(remote_ip, peer_mode, &args).map_err(|(_, error)| error)
}

/// Wait for the session to end on its own, the duration to elapse, or an
/// interrupt. Returns true when the duration elapsed.
fn wait_for_end_or_interrupt(handle: &SessionHandle, duration: Option<Duration>) -> bool {
    let started = Instant::now();
    let deadline = duration.map(|duration| started + duration);
    let mut next_progress = started + PROGRESS_INTERVAL;
    while !interrupt::interrupted() {
        let poll = Instant::now() + INTERRUPT_POLL;
        let slice = deadline.map_or(poll, |deadline| poll.min(deadline));
        if handle.wait_inactive_until(slice) {
            return false;
        }
        if deadline.is_some_and(|deadline| slice >= deadline) {
            return true;
        }
        if Instant::now() >= next_progress {
            next_progress += PROGRESS_INTERVAL;
            let counters = handle.snapshot().counters;
            eprintln!(
                "{}",
                report::progress_line(&counters, started.elapsed().as_secs())
            );
        }
    }
    false
}

/// The CLI's own deadline is not an operator stop: a run that never saw media failed.
fn fail_if_never_connected(result: &mut SessionResult, seconds: f64) {
    if !result.ok || result.media_flowed() {
        return;
    }
    let accepted = |messages: &[String]| messages.iter().any(|name| name == "/MESG_QUICKCONN_ACK");
    let mut message = if accepted(&result.messages_sent) || accepted(&result.messages_received) {
        format!("the peer connected, but no media flowed within {seconds} s")
    } else {
        format!("no peer connected within {seconds} s")
    };
    if !result.reject_text.is_empty() {
        message.push_str("; this station refused the last request: ");
        message.push_str(&result.reject_text);
    }
    if let Some(note) = &result.ignored_sender {
        message.push_str("; ");
        message.push_str(note);
    }
    result.ok = false;
    result.error.clone_from(&message);
    result.failure = Some(crate::station::SessionError::Timeout(message));
}

fn run_continuous(
    settings: StationSettings,
    timeout: f64,
    duration: Option<f64>,
    options: SessionOptions,
) -> SessionResult {
    let span = duration.map(|duration| {
        Duration::try_from_secs_f64(duration)
            .ok()
            .filter(|span| duration > 0.0 && Instant::now().checked_add(*span).is_some())
            .ok_or(duration)
    });
    let span = match span.transpose() {
        Ok(span) => span,
        Err(duration) => {
            return SessionResult {
                error: format!("duration must be finite and greater than zero, got {duration}"),
                failure: Some(crate::station::SessionError::Configuration(
                    "invalid continuous duration".into(),
                )),
                ..Default::default()
            }
        }
    };
    let runtime = SessionRuntime::new();
    let handle = match runtime.start(SessionConfig::new(settings, timeout, options)) {
        Ok(handle) => handle,
        Err(error) => {
            return SessionResult {
                error: error.to_string(),
                failure: Some(error),
                ..Default::default()
            }
        }
    };
    let deadline_passed = wait_for_end_or_interrupt(&handle, span);
    handle.stop();
    let snapshot = handle.wait();
    let mut result = snapshot.result.unwrap_or_else(|| SessionResult {
        error: snapshot
            .error
            .unwrap_or_else(|| "session runtime exited without a result".into()),
        failure: snapshot.failure,
        ..Default::default()
    });
    if let Some(seconds) = duration.filter(|_| deadline_passed) {
        fail_if_never_connected(&mut result, seconds);
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::cli::{Cli, Commands};
    use clap::Parser;

    pub(super) fn listen_args(extra: &[&str]) -> OperatorSessionArgs {
        let argv = ["rusty-lola", "listen"]
            .into_iter()
            .chain(extra.iter().copied());
        match Cli::try_parse_from(argv).expect("parse listen").cmd {
            Some(Commands::Listen { options, .. }) => options,
            _ => panic!("expected listen"),
        }
    }

    #[test]
    fn record_and_report_flags_parse_and_map_onto_session_options() {
        let args = listen_args(&["--record", "/rec/dir", "--report", "/out/run.json"]);
        assert_eq!(
            args.report.as_deref(),
            Some(std::path::Path::new("/out/run.json"))
        );
        let settings = apply_operator_overrides(default_settings(), None, &args);
        let options = session_options(&args, "listen", &settings).unwrap();
        assert!(options.record);
        assert_eq!(
            options.record_dir.as_deref(),
            Some(std::path::Path::new("/rec/dir"))
        );
    }

    #[test]
    fn recording_is_off_without_the_flag_and_follows_enabled_settings() {
        let args = listen_args(&[]);
        let options = session_options(&args, "listen", &default_settings()).unwrap();
        assert!(!options.record);
        assert!(options.record_dir.is_none());
        let mut settings = default_settings();
        settings.recording.enabled = true;
        settings.recording.path = "/from/settings".into();
        let options = session_options(&args, "listen", &settings).unwrap();
        assert!(options.record);
        assert_eq!(
            options.record_dir.as_deref(),
            Some(std::path::Path::new("/from/settings"))
        );
    }

    #[test]
    fn continuous_run_returns_when_the_session_ends_before_the_duration() {
        let mut options = SessionOptions::demo();
        options.peer_mode = "no-such-peer-mode".into();
        let started = Instant::now();
        let result = run_continuous(default_settings(), 1.0, Some(30.0), options);
        assert!(started.elapsed() < Duration::from_secs(2));
        assert!(!result.ok);
    }
}

#[cfg(test)]
#[path = "operator_tests.rs"]
mod flag_tests;
