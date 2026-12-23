use super::client::client_session;
use super::control::{build_session_control, resolve_peer_ipv4, STATUS_REPLY_KINDS};
use super::outcome::{finish_media_outcome, media_shortfall};
use super::peer::{peer_session_body, peer_thread, PeerPorts, PeerSockets};
use super::preflight::check_backend_settings;
use super::probe::send_control_with_retries;
use super::types::{resolve_mode, session_lock};
use super::{PeerRole, SessionOptions, SessionResult, SessionRuntimeControl};
use crate::config::StationSettings;
use crate::net::{check_reachable, Udp};
use crate::protocol::MESG_CHECKLOLASTATUS;
use crate::station::sync::lock_unpoison;
use serde_json::json;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

/// Run a station session (loopback / remote / listen). A failed result always
/// carries a non-empty `error`.
pub fn run_session(
    mut settings: StationSettings,
    timeout: f64,
    options: SessionOptions,
) -> SessionResult {
    if !timeout.is_finite() || !(0.001..=86400.0).contains(&timeout) {
        return *failed_result(crate::station::SessionError::Configuration(
            "timeout must be finite and between 0.001 and 86400 seconds".into(),
        ));
    }
    // Profile and CLI overrides are applied by now; catch bad values before streaming.
    if let Err(error) = settings.validate() {
        return *failed_result(crate::station::SessionError::Configuration(
            error.to_string(),
        ));
    }
    let peer_role = match validate_session_start(&options) {
        Ok(role) => role,
        Err(result) => return *result,
    };
    if let Err(error) = check_backend_settings(&settings, &options) {
        return *failed_result(error);
    }
    let _guard = if options.serialize_loopback && peer_role == PeerRole::Loopback {
        Some(lock_unpoison(session_lock()))
    } else {
        None
    };
    let mut result = initial_result(peer_role);
    if let Err(error) = configure_session_mode(&mut settings, &options, &mut result) {
        result.error = error.to_string();
        result.failure = Some(error);
        return result;
    }
    if !apply_reachability_precheck(&settings, &options, peer_role, &mut result) {
        return result;
    }
    if peer_role == PeerRole::Listen {
        return run_listening_session(settings, timeout, options, result);
    }
    run_initiator_session(settings, timeout, options, peer_role, result)
}

fn validate_session_start(options: &SessionOptions) -> Result<PeerRole, Box<SessionResult>> {
    options.validate_duration().map_err(failed_result)?;
    if options.persistent && options.runtime_control.is_none() {
        return Err(failed_result(crate::station::SessionError::Configuration(
            "persistent sessions require SessionRuntime ownership".into(),
        )));
    }
    PeerRole::parse(&options.peer_mode).map_err(failed_result)
}

fn failed_result(error: crate::station::SessionError) -> Box<SessionResult> {
    Box::new(SessionResult {
        error: error.to_string(),
        failure: Some(error),
        ..Default::default()
    })
}

fn initial_result(peer_role: PeerRole) -> SessionResult {
    let mut result = SessionResult {
        camera_backend: String::new(),
        audio_backend: String::new(),
        media_transport: "udp".into(),
        peer_mode: peer_role.as_str().into(),
        network_monitor_report: json!({}),
        ..Default::default()
    };
    result.states.push("IDLE".into());
    result
}

/// Applies the camera catalog mode, if one is used, to the settings of a session.
#[doc(hidden)]
pub fn configure_session_mode(
    settings: &mut StationSettings,
    options: &SessionOptions,
    result: &mut SessionResult,
) -> Result<(), crate::station::SessionError> {
    if let Some(mode) = resolve_mode(settings, options)? {
        settings.video.width = mode.width;
        settings.video.height = mode.height;
        if let Some(fps) = options
            .frame_rate
            .filter(|fps| !(1..=mode.max_fps).contains(fps))
        {
            return Err(crate::station::SessionError::Configuration(format!(
                "frame rate {fps} is outside 1..={} of camera mode {}",
                mode.max_fps, mode.mode_id
            )));
        }
        settings.video.fps = match options.frame_rate {
            Some(fps) => fps,
            None if settings.video.fps > mode.max_fps => {
                eprintln!(
                    "notice: camera mode {} runs at {} fps at most, not at {}",
                    mode.mode_id, mode.max_fps, settings.video.fps
                );
                mode.max_fps
            }
            None => settings.video.fps,
        };
        settings.video.bpp = mode.bits_per_pixel();
        result.camera_mode_id = mode.mode_id;
    } else {
        result.camera_mode_id = settings.video.camera_mode_id.clone();
    }
    result.media_transport = "udp".into();
    result.raw_plane_used = false;
    // Catalog-derived geometry was not covered by the early check.
    settings
        .validate()
        .map_err(|error| crate::station::SessionError::Configuration(error.to_string()))?;
    Ok(())
}

fn apply_reachability_precheck(
    settings: &StationSettings,
    options: &SessionOptions,
    peer_role: PeerRole,
    result: &mut SessionResult,
) -> bool {
    if let Err(error) = record_reachability_precheck(settings, options, peer_role, result) {
        result.error = error.to_string();
        result.failure = Some(error);
        return false;
    }
    true
}

fn record_reachability_precheck(
    settings: &StationSettings,
    options: &SessionOptions,
    peer_role: PeerRole,
    result: &mut SessionResult,
) -> Result<(), crate::station::SessionError> {
    let enabled = options
        .precheck_reachable
        .unwrap_or(settings.network.precheck_reachable);
    if !enabled || peer_role == PeerRole::Loopback {
        return Ok(());
    }
    let timeout_ms = options
        .reachability_timeout_ms
        .unwrap_or(settings.network.reachability_timeout_ms);
    let reachability = check_reachable(&settings.network.remote_ip, timeout_ms, 1);
    result.reachable = Some(reachability.ok);
    result.rtt_ms = reachability.rtt_ms;
    if reachability.ok {
        return Ok(());
    }
    Err(crate::station::SessionError::Transport(format!(
        "reachability precheck failed: {}",
        reachability.reason
    )))
}

fn run_listening_session(
    settings: StationSettings,
    timeout: f64,
    options: SessionOptions,
    mut result: SessionResult,
) -> SessionResult {
    let shared = Arc::new(Mutex::new(SessionResult::default()));
    let outcome = peer_session_body(
        settings.clone(),
        PeerPorts {
            control: settings.network.control_port,
            audio: settings.network.audio_port,
            video: settings.network.video_port,
        },
        options.clone(),
        shared.clone(),
        timeout.max(5.0),
    );
    merge_listener_result(&mut result, lock_unpoison(&shared).clone());
    finish_listener_outcome(&mut result, &options, outcome);
    result
}

pub(super) fn merge_listener_result(result: &mut SessionResult, peer_result: SessionResult) {
    let states = std::mem::take(&mut result.states);
    let camera_mode_id = std::mem::take(&mut result.camera_mode_id);
    let peer_mode = result.peer_mode.clone();
    let reachable = result.reachable;
    let rtt_ms = result.rtt_ms;
    *result = peer_result;
    result.states = states;
    result.peer_mode = peer_mode;
    result.reachable = reachable;
    result.rtt_ms = rtt_ms;
    if result.camera_mode_id.is_empty() {
        result.camera_mode_id = camera_mode_id;
    }
}

pub(super) fn finish_listener_outcome(
    result: &mut SessionResult,
    options: &SessionOptions,
    outcome: Result<(), crate::station::SessionError>,
) {
    if !result.rejected {
        let cut_short = result.peer_disconnected() && !media_shortfall(result, options).is_empty();
        let end = match &outcome {
            Err(crate::station::SessionError::PeerDisconnect(_)) => Some("STOPPED"),
            Ok(()) if cut_short => Some("STOPPED"),
            Ok(()) => Some("STREAMING"),
            Err(_) => None,
        };
        if let Some(end) = end {
            result.states.push(end.into());
            result.states.push("IDLE".into());
        }
    }
    finish_media_outcome(result, options, outcome);
}

/// The diagnostic peer's thread, its view of the session and its own stop.
struct LoopbackPeer {
    handle: thread::JoinHandle<()>,
    shared: Arc<Mutex<SessionResult>>,
    control: SessionRuntimeControl,
}

struct InitiatorPeer {
    control: u16,
    audio: u16,
    video: u16,
    host: String,
    loopback: Option<LoopbackPeer>,
}

fn run_initiator_session(
    mut settings: StationSettings,
    timeout: f64,
    options: SessionOptions,
    peer_role: PeerRole,
    mut result: SessionResult,
) -> SessionResult {
    // The diagnostic session never leaves the host, whatever the profile says.
    if peer_role == PeerRole::Loopback {
        let network = &mut settings.network;
        for address in [
            &mut network.local_ip,
            &mut network.remote_ip,
            &mut network.bind_ip,
        ] {
            *address = "127.0.0.1".into();
        }
    }
    let peer = match establish_initiator_peer(&settings, &options, timeout, peer_role) {
        Ok(peer) => peer,
        Err(error) => {
            result.error = error.to_string();
            result.failure = Some(error);
            return result;
        }
    };
    let mut outcome = client_session(
        &settings,
        &options,
        &mut result,
        timeout,
        peer.control,
        peer.audio,
        peer.video,
        &peer.host,
    );
    if let Some(loopback) = peer.loopback {
        // A peer whose client gave up would otherwise wait out its own deadline.
        if outcome.is_err() || result.rejected || super::types::session_cancelled(&options) {
            loopback.control.cancel();
        }
        let _ = loopback.handle.join();
        let peer_outcome = merge_loopback_peer(&mut result, &lock_unpoison(&loopback.shared));
        outcome = outcome.and(peer_outcome);
    }
    finish_media_outcome(&mut result, &options, outcome);
    if result.ok && result.states.last().map(String::as_str) != Some("IDLE") {
        result.states.push("IDLE".into());
    }
    result
}

fn establish_initiator_peer(
    settings: &StationSettings,
    options: &SessionOptions,
    timeout: f64,
    peer_role: PeerRole,
) -> Result<InitiatorPeer, crate::station::SessionError> {
    if peer_role == PeerRole::Remote {
        return Ok(InitiatorPeer {
            control: settings.network.control_port,
            audio: settings.network.audio_port,
            video: settings.network.video_port,
            host: settings.network.remote_ip.clone(),
            loopback: None,
        });
    }
    let (sockets, ports) = PeerSockets::bind_ephemeral("127.0.0.1")?;
    let shared = Arc::new(Mutex::new(SessionResult::default()));
    let thread_settings = settings.clone();
    let control = SessionRuntimeControl::default();
    let mut thread_options = options.clone();
    thread_options.runtime_control = Some(control.clone());
    let thread_shared = shared.clone();
    let handle = thread::spawn(move || {
        peer_thread(
            thread_settings,
            sockets,
            thread_options,
            thread_shared,
            timeout.max(5.0),
        )
    });
    let host = "127.0.0.1".to_string();
    Ok(InitiatorPeer {
        control: ports.control,
        audio: ports.audio,
        video: ports.video,
        host,
        loopback: Some(LoopbackPeer {
            handle,
            shared,
            control,
        }),
    })
}

/// Takes the diagnostic peer's view over; returns the failure it recorded.
fn merge_loopback_peer(
    result: &mut SessionResult,
    peer: &SessionResult,
) -> Result<(), crate::station::SessionError> {
    if result.bounce_back.is_none() {
        result.bounce_back = peer.bounce_back;
    }
    if result.chat_messages.is_empty() {
        result.chat_messages = peer.chat_messages.clone();
    }
    if result.audio_signal_active.is_none() {
        result.audio_signal_active = peer.audio_signal_active;
    }
    if peer.rejected {
        result.rejected = true;
        result.reject_text = peer.reject_text.clone();
    }
    result
        .cleanup_warnings
        .extend(peer.cleanup_warnings.iter().cloned());
    peer.failure.clone().map_or(Ok(()), Err)
}

/// Perform only the control-plane availability check. No media transport,
/// camera, audio backend, or QUICKCONN negotiation is opened from this API.
pub fn run_check_only(
    mut settings: StationSettings,
    timeout: f64,
    options: SessionOptions,
) -> SessionResult {
    let peer_role = match PeerRole::parse(&options.peer_mode) {
        Ok(role) => role,
        Err(error) => {
            return SessionResult {
                error: error.to_string(),
                failure: Some(error),
                ..Default::default()
            }
        }
    };
    let peer_mode = peer_role.as_str();
    let mut result = SessionResult {
        media_transport: "udp".into(),
        peer_mode: peer_mode.into(),
        network_monitor_report: json!({}),
        ..Default::default()
    };
    result.states.push("IDLE".into());
    let mode = match resolve_mode(&settings, &options) {
        Ok(mode) => mode,
        Err(error) => {
            result.error = error.to_string();
            result.failure = Some(error);
            return result;
        }
    };
    if let Some(mode) = mode {
        settings.video.width = mode.width;
        settings.video.height = mode.height;
        result.camera_mode_id = mode.mode_id;
    } else {
        result.camera_mode_id = settings.video.camera_mode_id.clone();
    }
    if !timeout.is_finite() || timeout <= 0.0 {
        result.error = "check timeout must be finite and greater than zero".into();
        result.failure = Some(crate::station::SessionError::Configuration(
            result.error.clone(),
        ));
        return result;
    }
    if let Err(error) = record_reachability_precheck(&settings, &options, peer_role, &mut result) {
        result.error = error.to_string();
        result.failure = Some(error);
        return result;
    }
    if super::types::session_cancelled(&options) {
        result.error = "session cancelled before status check".into();
        result.failure = Some(crate::station::SessionError::PeerDisconnect(
            result.error.clone(),
        ));
        return result;
    }
    let bind_port = if peer_role == PeerRole::Remote {
        settings.network.control_port
    } else {
        0
    };
    let socket = match Udp::bind(&settings.network.bind_ip, bind_port) {
        Ok(socket) => socket,
        Err(error) => {
            result.error = error.to_string();
            result.failure = Some(crate::station::SessionError::Transport(
                result.error.clone(),
            ));
            return result;
        }
    };
    let peer = match resolve_peer_ipv4(&settings.network.remote_ip, settings.network.control_port) {
        Ok(peer) => peer,
        Err(error) => {
            result.error = error.to_string();
            result.failure = Some(error);
            return result;
        }
    };
    let check = match build_session_control(
        &settings,
        MESG_CHECKLOLASTATUS,
        &settings.network.local_ip,
        &settings.network.remote_ip,
        "",
        None,
    ) {
        Ok(check) => check,
        Err(error) => {
            result.error = error.to_string();
            result.failure = Some(crate::station::SessionError::ControlHandshake(
                result.error.clone(),
            ));
            return result;
        }
    };
    result.states.push("WAITING_STATUS".into());
    let started = Instant::now();
    let outcome = send_control_with_retries(
        &socket,
        &check,
        peer,
        &settings,
        started + Duration::from_secs_f64(timeout),
        options.runtime_control.as_ref(),
        STATUS_REPLY_KINDS,
        &mut result.messages_sent,
        "/MESG_CHECKLOLASTATUS",
    );
    match outcome {
        Ok(message) if message.name == "/MESG_CHECKLOLASTATUS_ACK" => {
            result.rtt_ms = Some(started.elapsed().as_secs_f64() * 1000.0);
            result.messages_received.push(message.name);
            result.states.push("READY".into());
            result.states.push("IDLE".into());
            result.ok = true;
        }
        Ok(message) => {
            result.error = format!("expected STATUS_ACK got {}", message.name);
            result.failure = Some(crate::station::SessionError::ControlHandshake(
                result.error.clone(),
            ));
        }
        Err(error) => {
            result.error = error.to_string();
            result.failure = Some(error);
        }
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::default_settings;

    #[test]
    fn reachability_precheck_keeps_loopback_off_the_network() {
        let mut options = SessionOptions::demo();
        options.precheck_reachable = Some(true);
        let mut result = SessionResult::default();

        record_reachability_precheck(
            &default_settings(),
            &options,
            PeerRole::Loopback,
            &mut result,
        )
        .expect("loopback precheck is skipped");

        assert_eq!(result.reachable, None);
        assert_eq!(result.rtt_ms, None);
    }
}
