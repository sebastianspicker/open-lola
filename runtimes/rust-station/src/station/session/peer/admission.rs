//! Responder admission: status checks, the QUICKCONN decision and its reply.

use super::super::control::{
    build_session_control, recv_control_until, send_control_datagram_or_drop,
    send_control_datagram_or_fault, validate_incoming_control, QuickconnAckCache,
};
use super::super::preflight::check_frame_fragments;
use super::super::{SessionOptions, SessionResult};
use super::handshake::{quickconn_capabilities, record_received, record_sent};
use super::reject::{peer_rejection_reason, rejection_detail};
use super::PeerNegotiation;
use crate::config::StationSettings;
use crate::net::Udp;
use crate::protocol::{
    decode_mesg, MediaSettings as ProtocolMediaSettings, Mesg, MESG_CHECKLOLASTATUS_ACK,
    MESG_QUICKCONN_ACK,
};
use crate::station::sync::lock_unpoison;
use crate::station::SessionError;
use serde_json::Value;
use std::net::{IpAddr, SocketAddr};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// How long a waiting listener offers a reply that the network refuses. Longer than an
/// initiator repeats its request, so nobody waits for the reply any more.
const REPLY_RETRY_WINDOW: Duration = Duration::from_secs(6);
const INITIAL_NEGOTIATION_KINDS: &[&str] = &["/MESG_CHECKLOLASTATUS", "/MESG_QUICKCONN"];

/// What the listener needs to hear and answer its peer before the session.
#[derive(Clone, Copy)]
pub(super) struct Listener<'a> {
    pub(super) settings: &'a StationSettings,
    pub(super) options: &'a SessionOptions,
    pub(super) shared: &'a Arc<Mutex<SessionResult>>,
    pub(super) socket: &'a Udp,
}

/// A persistent listener outlives a refusal and waits for the next request.
pub(super) fn waits_on(options: &SessionOptions) -> bool {
    options.persistent && options.peer_mode.eq_ignore_ascii_case("listen")
}

/// A persistent listener waits for its peer until the operator cancels it;
/// its receive loop polls cancellation every 10 ms. Finite diagnostic runs
/// keep the caller's timeout.
pub(super) fn listener_negotiation_deadline(
    options: &SessionOptions,
    timeout: Duration,
) -> Instant {
    let now = Instant::now();
    if options.persistent {
        return now
            .checked_add(Duration::from_secs(365 * 86_400))
            .unwrap_or(now + timeout);
    }
    now + timeout
}

#[cfg(test)]
pub(super) fn negotiate_peer(
    settings: &StationSettings,
    options: &SessionOptions,
    shared: &Arc<Mutex<SessionResult>>,
    control_socket: &Udp,
    deadline: Instant,
) -> Result<Option<PeerNegotiation>, SessionError> {
    negotiate_peer_with(settings, options, shared, control_socket, deadline, || {
        super::super::preflight::preflight_devices(settings, options)
    })
}

/// Waits for the peer's QUICKCONN and answers it; `None` means refused. A device
/// that `preflight` cannot open is refused with a REJECT carrying the reason
/// instead of an ACK followed by DISCONNECT.
pub(super) fn negotiate_peer_with(
    settings: &StationSettings,
    options: &SessionOptions,
    shared: &Arc<Mutex<SessionResult>>,
    control_socket: &Udp,
    deadline: Instant,
    preflight: impl FnOnce() -> Result<(), SessionError>,
) -> Result<Option<PeerNegotiation>, SessionError> {
    let listener = Listener {
        settings,
        options,
        shared,
        socket: control_socket,
    };
    let (mut message, mut addr) = listener.receive(None, deadline, INITIAL_NEGOTIATION_KINDS)?;
    let control_peer = addr;
    record_received(shared, &message.name);
    // The initiator re-sends an unanswered status check. Every repeat is
    // acknowledged again so a lost acknowledgement cannot stall the handshake.
    while message.name == "/MESG_CHECKLOLASTATUS" {
        listener.acknowledge_status(addr)?;
        (message, addr) =
            listener.receive(Some(control_peer), deadline, INITIAL_NEGOTIATION_KINDS)?;
        record_received(shared, &message.name);
    }
    if message.name != "/MESG_QUICKCONN" {
        return Err(SessionError::ControlHandshake(format!(
            "peer expected QUICKCONN got {}",
            message.name
        )));
    }
    let capabilities = match quickconn_capabilities(&message, options) {
        Ok(capabilities) => capabilities,
        Err(error) => {
            let reason = format!("invalid media settings: {error}");
            listener.reject(addr, &reason, &reason, deadline)?;
            return Ok(None);
        }
    };
    lock_unpoison(shared).capabilities = capabilities.clone();
    if let Some(reason) = peer_rejection_reason(settings, options, &capabilities) {
        let detail = rejection_detail(reason, settings, options, &capabilities);
        listener.reject(addr, reason, &detail, deadline)?;
        return Ok(None);
    }
    let ack_media = peer_ack_media(&capabilities);
    // The peer chooses size and compression, so only its frame can be judged.
    if let Err(error) = check_frame_fragments(
        settings,
        options,
        (ack_media.width, ack_media.height),
        ack_media.bits_per_pixel,
        ack_media.compression == 1,
    ) {
        let reason = "video frame too large for the packet size";
        listener.reject(addr, reason, &format!("{reason}: {error}"), deadline)?;
        return Ok(None);
    }
    if let Err(error) = preflight() {
        // The peer gets a fixed ASCII reason; the device detail (names, links) stays local.
        let detail = format!("device unavailable: {error}");
        listener.reject(addr, "device unavailable", &detail, deadline)?;
        return Ok(None);
    }
    let ack = build_session_control(
        settings,
        MESG_QUICKCONN_ACK,
        &settings.network.local_ip,
        &settings.network.remote_ip,
        "",
        Some(&ack_media),
    )
    .map_err(|error| SessionError::ControlHandshake(error.to_string()))?;
    if !listener.answer_quickconn(addr, &ack, deadline)? {
        return Ok(None);
    }
    record_sent(shared, "/MESG_QUICKCONN_ACK");
    Ok(Some(PeerNegotiation {
        addr,
        ack_media,
        ack: QuickconnAckCache::new(ack),
    }))
}

impl Listener<'_> {
    fn acknowledge_status(&self, peer: SocketAddr) -> Result<(), SessionError> {
        let settings = self.settings;
        let ack = build_session_control(
            settings,
            MESG_CHECKLOLASTATUS_ACK,
            &settings.network.local_ip,
            &settings.network.remote_ip,
            "",
            None,
        )
        .map_err(|error| SessionError::ControlHandshake(error.to_string()))?;
        // A dropped acknowledgement is a lost datagram; the initiator repeats its check.
        if send_control_datagram_or_drop(self.socket, &ack, peer)? {
            record_sent(self.shared, "/MESG_CHECKLOLASTATUS_ACK");
        }
        Ok(())
    }

    /// Sends the reply to a QUICKCONN. A dropped reply is sent again for each
    /// repeated request. If none gets out by `deadline`, the send fault is the
    /// session's error; a listener that waits on gives up earlier and returns false,
    /// because the peer's next attempt starts with a status check.
    pub(super) fn answer_quickconn(
        &self,
        peer: SocketAddr,
        reply: &[u8],
        deadline: Instant,
    ) -> Result<bool, SessionError> {
        let waits_on = waits_on(self.options);
        let until = if waits_on {
            deadline.min(Instant::now() + REPLY_RETRY_WINDOW)
        } else {
            deadline
        };
        while let Some(fault) = send_control_datagram_or_fault(self.socket, reply, peer)? {
            match self.receive(Some(peer), until, &["/MESG_QUICKCONN"]) {
                Ok(_) => {}
                Err(SessionError::Timeout(_)) if waits_on => {
                    eprintln!("listen: the reply to the peer was not sent: {fault}; still waiting");
                    return Ok(false);
                }
                Err(SessionError::Timeout(_)) => return Err(fault),
                Err(other) => return Err(other),
            }
        }
        Ok(true)
    }

    /// Drops the repeats of a refused request that arrived while it was judged. Each
    /// would count as a new request of a peer that has its answer.
    pub(super) fn drop_waiting_repeats(&self, peer: SocketAddr) -> Result<(), SessionError> {
        let until = Instant::now() + Duration::from_millis(20);
        while let Ok((message, _)) = self.receive(Some(peer), until, INITIAL_NEGOTIATION_KINDS) {
            if message.name == "/MESG_CHECKLOLASTATUS" {
                record_received(self.shared, &message.name);
                return self.acknowledge_status(peer);
            }
        }
        Ok(())
    }

    /// The next accepted control message from the configured peer.
    pub(super) fn receive(
        &self,
        expected_sender: Option<SocketAddr>,
        deadline: Instant,
        accepted_kinds: &[&str],
    ) -> Result<(Mesg, SocketAddr), SessionError> {
        let Self {
            settings,
            options,
            shared,
            socket,
        } = *self;
        let mut discarded = 0_u64;
        let mut foreign = (0_u64, None);
        let received = recv_control_until(
            socket,
            deadline,
            options.runtime_control.as_ref(),
            "session cancelled during listener negotiation",
            |data, sender| {
                if sender.ip().to_string() != settings.network.remote_ip {
                    foreign = (foreign.0 + 1, Some(sender.ip()));
                    return None;
                }
                if expected_sender.is_some_and(|expected| sender != expected)
                    || (!options.is_loopback() && sender.port() != settings.network.control_port)
                {
                    return None;
                }
                let message = decode_mesg(data).ok().filter(|message| {
                    validate_incoming_control(message, sender, settings, expected_sender, true)
                        .is_ok()
                        && accepted_kinds.contains(&message.name.as_str())
                });
                discarded += u64::from(message.is_none());
                message.map(|message| (message, sender))
            },
        );
        // Kept for a wait that ends by cancellation, which carries no detail itself.
        if let Some(note) = foreign_sender_note(foreign, &settings.network.remote_ip) {
            lock_unpoison(shared).ignored_sender = Some(note);
        }
        received?.ok_or_else(|| {
            SessionError::Timeout(listener_timeout_message(
                discarded,
                foreign,
                &settings.network.remote_ip,
            ))
        })
    }
}

pub(super) fn peer_ack_media(
    capabilities: &std::collections::BTreeMap<String, Value>,
) -> ProtocolMediaSettings {
    let value = |key| capabilities.get(key).and_then(Value::as_i64).unwrap_or(0) as u32;
    ProtocolMediaSettings {
        sample_rate: value("SR"),
        bits_per_sample: value("BPS"),
        channels: value("CHNLS"),
        fps: value("FPS"),
        bits_per_pixel: value("BPP"),
        width: value("X"),
        height: value("Y"),
        compression: value("COMP"),
        bayer: value("BAYER"),
    }
}

/// Explain a listener deadline, naming datagrams dropped for coming from an unexpected IP.
pub(super) fn listener_timeout_message(
    discarded: u64,
    (foreign, last_foreign): (u64, Option<IpAddr>),
    remote_ip: &str,
) -> String {
    let mut message = format!(
        "listener control negotiation deadline elapsed after discarding {discarded} invalid control datagrams"
    );
    if let Some(note) = foreign_sender_note((foreign, last_foreign), remote_ip) {
        message.push_str("; ");
        message.push_str(&note);
    }
    message
}

fn foreign_sender_note(
    (foreign, last_foreign): (u64, Option<IpAddr>),
    remote_ip: &str,
) -> Option<String> {
    last_foreign.map(|sender| {
        format!(
            "ignored {foreign} datagram(s) from {sender}; expected remote_ip {remote_ip} (set --remote-ip)"
        )
    })
}
