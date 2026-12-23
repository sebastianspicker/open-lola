//! Status and handshake requests, repeated until answered: LoLa control has no
//! transport acknowledgement, so one lost datagram must not decide the outcome.

use super::control::{
    build_session_control, recv_control_until, recv_valid_control_until,
    send_control_datagram_or_fault, validate_incoming_control,
};
use super::SessionRuntimeControl;
use crate::config::StationSettings;
use crate::net::Udp;
use crate::protocol::{decode_mesg, MESG_CHECKLOLASTATUS};
use crate::station::SessionError;
use std::net::SocketAddr;
use std::time::{Duration, Instant};

/// Interval after which an unanswered request is sent again.
pub(super) const HANDSHAKE_RETRY_INTERVAL: Duration = Duration::from_millis(500);

/// Sends `datagram` at every retry interval until `receive` yields a value.
/// `receive` waits until the instant it is given and reports `Timeout` when
/// nothing came; `Ok(None)` means `deadline` passed. A send that never got out
/// ends with its own fault instead.
fn probe_until<T>(
    socket: &Udp,
    datagram: &[u8],
    peer: SocketAddr,
    deadline: Instant,
    mut on_sent: impl FnMut(),
    mut receive: impl FnMut(Instant) -> Result<T, SessionError>,
) -> Result<Option<T>, SessionError> {
    let (mut sent, mut fault) = (false, None);
    loop {
        let now = Instant::now();
        if now >= deadline {
            return fault.filter(|_| !sent).map_or(Ok(None), Err);
        }
        // A transient send fault is a lost datagram; the next retry resends it.
        match send_control_datagram_or_fault(socket, datagram, peer)? {
            None => {
                sent = true;
                on_sent();
            }
            dropped => fault = dropped,
        }
        match receive(deadline.min(now + HANDSHAKE_RETRY_INTERVAL)) {
            Err(SessionError::Timeout(_)) => {}
            other => return other.map(Some),
        }
    }
}

/// Sends one handshake datagram and waits for an accepted reply, re-sending
/// the same datagram until the deadline. Replies are validated by
/// `recv_valid_control_until`. A re-sent status check is answered again by the
/// responder; a re-sent `QUICKCONN` is re-acknowledged by the responder even
/// after it has moved on to media.
#[allow(clippy::too_many_arguments)]
pub(super) fn send_control_with_retries(
    control_socket: &Udp,
    datagram: &[u8],
    peer_addr: SocketAddr,
    settings: &StationSettings,
    deadline: Instant,
    runtime_control: Option<&SessionRuntimeControl>,
    accepted_kinds: &[&str],
    messages_sent: &mut Vec<String>,
    message_name: &str,
) -> Result<crate::protocol::Mesg, SessionError> {
    let reply = probe_until(
        control_socket,
        datagram,
        peer_addr,
        deadline,
        || messages_sent.push(message_name.into()),
        |until| {
            recv_valid_control_until(
                control_socket,
                peer_addr,
                settings,
                until,
                runtime_control,
                accepted_kinds,
            )
        },
    )?;
    reply.ok_or_else(|| {
        let attempts = messages_sent
            .iter()
            .filter(|name| name.as_str() == message_name)
            .count();
        SessionError::Timeout(if attempts == 0 {
            format!("no reply to {message_name} before the negotiation deadline")
        } else {
            format!("no reply to {message_name} after {attempts} attempt(s)")
        })
    })
}

/// What a status probe saw.
#[derive(Debug, Default)]
pub(crate) struct StatusProbe {
    pub(crate) rtt_ms: Option<f64>,
    pub(crate) malformed: u64,
    pub(crate) wrong_peer: u64,
    pub(crate) unexpected: u64,
}

/// Asks `peer` for its status until it acknowledges or `timeout` passes,
/// counting what else arrived.
pub(crate) fn probe_status(
    socket: &Udp,
    settings: &StationSettings,
    peer: SocketAddr,
    timeout: Duration,
) -> Result<StatusProbe, SessionError> {
    let request = build_session_control(
        settings,
        MESG_CHECKLOLASTATUS,
        &settings.network.local_ip,
        &settings.network.remote_ip,
        "",
        None,
    )
    .map_err(|error| SessionError::ControlHandshake(error.to_string()))?;
    let mut seen = StatusProbe::default();
    let started = Instant::now();
    let acknowledged = probe_until(
        socket,
        &request,
        peer,
        started + timeout,
        || {},
        |until| {
            let accept = |data: &[u8], sender: SocketAddr| {
                if sender != peer {
                    seen.wrong_peer += 1;
                    return None;
                }
                let Ok(message) = decode_mesg(data) else {
                    seen.malformed += 1;
                    return None;
                };
                if validate_incoming_control(&message, sender, settings, Some(peer), false).is_err()
                {
                    seen.wrong_peer += 1;
                } else if message.name == "/MESG_CHECKLOLASTATUS_ACK" {
                    return Some(());
                } else {
                    seen.unexpected += 1;
                }
                None
            };
            recv_control_until(socket, until, None, "status check cancelled", accept)?
                .ok_or_else(|| SessionError::Timeout("no status reply yet".into()))
        },
    )?;
    seen.rtt_ms = acknowledged.map(|()| started.elapsed().as_secs_f64() * 1000.0);
    Ok(seen)
}
