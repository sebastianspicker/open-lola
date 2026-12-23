#[cfg(test)]
use super::control::build_session_control;
use super::control::QuickconnAckCache;
use super::media::SessionMediaTransport;
use super::{SessionOptions, SessionResult};
use crate::config::{MediaTransportKind, StationSettings};
use crate::net::Udp;
#[cfg(test)]
use crate::protocol::decode_mesg;
use crate::protocol::MediaSettings as ProtocolMediaSettings;
use crate::station::sync::lock_unpoison;
use crate::station::SessionError;
#[cfg(test)]
use serde_json::Value;
use std::net::{IpAddr, SocketAddr};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

mod admission;
mod cleanup;
mod handshake;
mod listen;
#[cfg(test)]
#[path = "peer/listen_tests.rs"]
mod listen_tests;
#[cfg(test)]
#[path = "peer/negotiation_tests.rs"]
mod negotiation_tests;
mod reject;
mod relay;

use admission::{listener_negotiation_deadline, negotiate_peer_with, waits_on};
#[cfg(test)]
use admission::{listener_timeout_message, negotiate_peer, peer_ack_media};
use cleanup::ListenerControlCleanup;
use handshake::pump_peer_control;
#[cfg(test)]
use handshake::pump_peer_control_from;
#[cfg(test)]
use reject::peer_rejection_reason;
use reject::wait_on_after_rejection;

#[derive(Clone, Copy)]
pub(super) struct PeerPorts {
    pub(super) control: u16,
    pub(super) audio: u16,
    pub(super) video: u16,
}

pub(super) struct PeerSockets {
    control: Udp,
    audio: Udp,
    video: Udp,
}

impl PeerSockets {
    fn bind(host: &str, ports: PeerPorts) -> Result<Self, SessionError> {
        let bind = |port| {
            Udp::bind(host, port).map_err(|error| SessionError::Transport(error.to_string()))
        };
        Ok(Self {
            control: bind(ports.control)?,
            audio: bind(ports.audio)?,
            video: bind(ports.video)?,
        })
    }

    pub(super) fn bind_ephemeral(host: &str) -> Result<(Self, PeerPorts), SessionError> {
        let sockets = Self::bind(
            host,
            PeerPorts {
                control: 0,
                audio: 0,
                video: 0,
            },
        )?;
        let ports = sockets.ports()?;
        Ok((sockets, ports))
    }

    fn ports(&self) -> Result<PeerPorts, SessionError> {
        let local_port = |socket: &Udp| {
            socket
                .local_addr()
                .map(|address| address.port())
                .map_err(|error| SessionError::Transport(error.to_string()))
        };
        Ok(PeerPorts {
            control: local_port(&self.control)?,
            audio: local_port(&self.audio)?,
            video: local_port(&self.video)?,
        })
    }
}

pub(super) fn peer_thread(
    settings: StationSettings,
    sockets: PeerSockets,
    options: SessionOptions,
    shared: Arc<Mutex<SessionResult>>,
    timeout: f64,
) {
    if let Err(e) =
        peer_session_body_with_sockets(settings, sockets, options, shared.clone(), timeout)
    {
        if matches!(e, SessionError::PeerDisconnect(_)) {
            return;
        }
        let mut r = lock_unpoison(&shared);
        if r.error.is_empty() {
            r.error = e.to_string();
            r.failure = Some(e);
        }
    }
}
pub(super) fn peer_session_body(
    settings: StationSettings,
    ports: PeerPorts,
    options: SessionOptions,
    shared: Arc<Mutex<SessionResult>>,
    timeout: f64,
) -> Result<(), SessionError> {
    let sockets = PeerSockets::bind(&settings.network.bind_ip, ports)?;
    peer_session_body_with_sockets(settings, sockets, options, shared, timeout)
}

fn peer_session_body_with_sockets(
    settings: StationSettings,
    sockets: PeerSockets,
    options: SessionOptions,
    shared: Arc<Mutex<SessionResult>>,
    timeout: f64,
) -> Result<(), SessionError> {
    let ports = sockets.ports()?;
    let PeerSockets {
        control: ctrl,
        audio,
        video,
    } = sockets;
    let to = timeout.max(5.0);
    SessionError::from_socket_timeout(ctrl.set_timeout(to))?;
    let media_timeout = if options.persistent { 0.1 } else { to };
    SessionError::from_socket_timeout(audio.set_timeout(media_timeout))?;
    SessionError::from_socket_timeout(video.set_timeout(media_timeout))?;
    let Some((negotiation, npcap)) = admit_peer(&settings, &options, &shared, &ctrl, ports, to)?
    else {
        return Ok(());
    };
    let listens = options.peer_mode.eq_ignore_ascii_case("listen");
    let mut cleanup = ListenerControlCleanup::new(&settings, &ctrl, negotiation.addr, &shared);
    if !listens {
        cleanup.disarm();
    }
    if receive_peer_control_extras(
        &ctrl,
        &settings,
        &options,
        &shared,
        &negotiation.ack,
        negotiation.addr,
    )? {
        cleanup.disarm();
        return Ok(());
    }
    ctrl.set_timeout(0.001)
        .map_err(|error| SessionError::Transport(error.to_string()))?;
    let packet_size = settings.network.video_packet_size as usize;
    let n_frames = options.stream_frames.max(1);
    let mut media_transport = match npcap {
        Some(transport) => transport,
        None => open_peer_udp_transport(&options, audio, video, negotiation.addr, ports)?,
    };
    if listens {
        return run_listen_peer_media(
            &settings,
            &options,
            &shared,
            &ctrl,
            negotiation,
            ports,
            packet_size,
            n_frames,
            &mut media_transport,
            &mut cleanup,
        );
    }
    relay::run_peer_relay(
        &settings,
        &options,
        &shared,
        &ctrl,
        negotiation,
        ports,
        packet_size,
        n_frames,
        &mut media_transport,
    )
}

struct PeerNegotiation {
    addr: SocketAddr,
    ack_media: ProtocolMediaSettings,
    ack: QuickconnAckCache,
}

/// The accepted peer and the raw plane opened for it, if one was asked for.
type AdmittedPeer = (PeerNegotiation, Option<SessionMediaTransport>);

/// Waits for a peer this station accepts; `None` once a refusal ended the wait.
fn admit_peer(
    settings: &StationSettings,
    options: &SessionOptions,
    shared: &Arc<Mutex<SessionResult>>,
    control_socket: &Udp,
    ports: PeerPorts,
    timeout: f64,
) -> Result<Option<AdmittedPeer>, SessionError> {
    let deadline = listener_negotiation_deadline(options, Duration::from_secs_f64(timeout));
    let mut npcap = None;
    loop {
        let preflight = || {
            super::preflight::preflight_devices(settings, options)?;
            npcap = open_peer_npcap_transport(settings, options, ports)?;
            Ok(())
        };
        match negotiate_peer_with(
            settings,
            options,
            shared,
            control_socket,
            deadline,
            preflight,
        )? {
            Some(negotiation) => {
                // An earlier refusal says nothing about the session that follows.
                lock_unpoison(shared).reject_text.clear();
                return Ok(Some((negotiation, npcap)));
            }
            None if waits_on(options) => wait_on_after_rejection(shared),
            None => return Ok(None),
        }
    }
}

fn receive_peer_control_extras(
    control_socket: &Udp,
    settings: &StationSettings,
    options: &SessionOptions,
    shared: &Arc<Mutex<SessionResult>>,
    ack: &QuickconnAckCache,
    peer: SocketAddr,
) -> Result<bool, SessionError> {
    let deadline = Instant::now()
        + if options.control_extras {
            Duration::from_millis(400)
        } else {
            Duration::ZERO
        };
    let cancelled = || {
        options
            .runtime_control
            .as_ref()
            .is_some_and(|control| control.is_cancelled())
    };
    while Instant::now() < deadline && !cancelled() {
        if pump_peer_control(control_socket, ack, peer, settings, options, shared)? {
            return Ok(true);
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    Ok(false)
}

/// The raw plane, opened before the ACK so a wrong adapter refuses the peer.
fn open_peer_npcap_transport(
    settings: &StationSettings,
    options: &SessionOptions,
    ports: PeerPorts,
) -> Result<Option<SessionMediaTransport>, SessionError> {
    let requested_npcap = options
        .media_transport
        .unwrap_or(settings.network.media_transport)
        == MediaTransportKind::Npcap;
    if !requested_npcap {
        return Ok(None);
    }
    let remote_ip: IpAddr =
        settings.network.remote_ip.parse().map_err(|_| {
            SessionError::Configuration("Npcap requires a numeric peer address".into())
        })?;
    let peer = SocketAddr::new(remote_ip, settings.network.control_port);
    super::npcap::open_npcap_media_transport(settings, options, peer, ports.audio, ports.video)
        .map(Some)
}

fn open_peer_udp_transport(
    options: &SessionOptions,
    audio: Udp,
    video: Udp,
    peer: SocketAddr,
    ports: PeerPorts,
) -> Result<SessionMediaTransport, SessionError> {
    if options.is_loopback() {
        return Ok(SessionMediaTransport::diagnostic_udp(audio, video));
    }
    SessionMediaTransport::udp_from_bound_sockets(audio, video, peer.ip(), ports.audio, ports.video)
}

#[allow(clippy::too_many_arguments)]
fn run_listen_peer_media(
    settings: &StationSettings,
    options: &SessionOptions,
    shared: &Arc<Mutex<SessionResult>>,
    control_socket: &Udp,
    negotiation: PeerNegotiation,
    ports: PeerPorts,
    packet_size: usize,
    n_frames: u32,
    media_transport: &mut SessionMediaTransport,
    control_cleanup: &mut ListenerControlCleanup<'_>,
) -> Result<(), SessionError> {
    let primary = listen::run_listen_media(
        settings,
        options,
        shared,
        control_socket,
        negotiation.addr,
        ports.audio,
        ports.video,
        packet_size,
        n_frames,
        &negotiation.ack_media,
        media_transport,
        Some(&negotiation.ack),
        control_cleanup,
    );
    let cleanup = media_transport.shutdown();
    {
        let mut result = lock_unpoison(shared);
        super::lifecycle::record_cached_transport_stats(&mut result, media_transport.stats());
    }
    if let Err(error) = &cleanup {
        lock_unpoison(shared)
            .cleanup_warnings
            .push(format!("media transport: {error}"));
    }
    primary
}
