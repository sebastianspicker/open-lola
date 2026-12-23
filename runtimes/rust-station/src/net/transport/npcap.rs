use super::types::FaultTimer;
use super::{
    DatagramPoll, MediaKind, MediaTransport, ReceivedDatagram, TransportError, TransportStats,
};
use crate::net::pcap::{
    build_ethernet_ipv4_udp_frame, parse_ethernet_ipv4_udp_frame_borrowed, BorrowedUdpPacket,
    RawMediaPlane,
};
use std::collections::VecDeque;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::time::SystemTime;

/// The minimal capture surface used by the transport. It is hidden so tests can
/// exercise receive policy without it becoming an operator-facing Npcap
/// abstraction.
#[doc(hidden)]
pub trait CapturePlane {
    fn send(&self, frame: &[u8]) -> Result<(), String>;
    fn receive_with(
        &self,
        inspect: &mut dyn FnMut(&[u8], SystemTime) -> Option<ReceivedDatagram>,
    ) -> Result<DatagramPoll, String>;
    fn kernel_drop_snapshot(&self) -> Result<u64, String>;
    fn finalize(self: Box<Self>) -> Result<u64, String>;
}

impl CapturePlane for RawMediaPlane {
    fn send(&self, frame: &[u8]) -> Result<(), String> {
        Self::send(self, frame)
    }

    fn receive_with(
        &self,
        inspect: &mut dyn FnMut(&[u8], SystemTime) -> Option<ReceivedDatagram>,
    ) -> Result<DatagramPoll, String> {
        Self::receive_with(self, |frame, timestamp| inspect(frame, timestamp)).map(|polled| {
            match polled {
                Some(Some(datagram)) => DatagramPoll::Datagram(datagram),
                Some(None) => DatagramPoll::Discarded,
                None => DatagramPoll::Empty,
            }
        })
    }

    fn kernel_drop_snapshot(&self) -> Result<u64, String> {
        Self::kernel_drop_snapshot(self)
    }

    fn finalize(self: Box<Self>) -> Result<u64, String> {
        RawMediaPlane::finalize(*self)
    }
}

#[derive(Clone, Copy)]
struct ReceiveContract {
    source_ip: Ipv4Addr,
    peer_ip: Ipv4Addr,
    source_mac: [u8; 6],
    peer_mac: [u8; 6],
    audio_port: u16,
    video_port: u16,
    vlan_tag: Option<u16>,
    receives: [bool; 2],
}

pub struct NpcapMediaTransport {
    plane: Option<Box<dyn CapturePlane>>,
    source_ip: Ipv4Addr,
    peer_ip: Ipv4Addr,
    source_mac: [u8; 6],
    peer_mac: [u8; 6],
    audio_port: u16,
    video_port: u16,
    vlan_tag: Option<u16>,
    /// Which streams this side reads, indexed by `MediaKind`. Nothing polls
    /// the other one, so its packets must not end a drain.
    receives: [bool; 2],
    pending_audio: VecDeque<ReceivedDatagram>,
    pending_video: VecDeque<ReceivedDatagram>,
    audio_queue_depth: usize,
    video_queue_depth: usize,
    stats: TransportStats,
    /// One fault run per stream, so audio successes cannot hide a video path that always fails.
    send_faults: [FaultTimer; 2],
    receive_faults: FaultTimer,
}

impl NpcapMediaTransport {
    #[allow(clippy::too_many_arguments)]
    pub fn open(
        device: &str,
        source_ip: Ipv4Addr,
        peer_ip: Ipv4Addr,
        source_mac: [u8; 6],
        peer_mac: [u8; 6],
        audio_port: u16,
        video_port: u16,
        vlan_tag: Option<u16>,
        receives: [bool; 2],
    ) -> Result<Self, String> {
        if source_ip.is_loopback() || peer_ip.is_loopback() {
            return Err("Npcap is limited to direct non-loopback IPv4 LAN peers".into());
        }
        if source_mac == [0; 6] || peer_mac == [0; 6] {
            return Err("Npcap requires resolved local and peer MAC addresses".into());
        }
        if audio_port == 0 || video_port == 0 || audio_port == video_port {
            return Err("audio/video ports must be distinct and nonzero".into());
        }
        let plane = RawMediaPlane::try_open(Some(device))?;
        let ports: Vec<u16> = [audio_port, video_port]
            .into_iter()
            .zip(receives)
            .filter_map(|(port, received)| received.then_some(port))
            .collect();
        plane.install_filter(peer_ip, source_ip, &ports, vlan_tag)?;
        Ok(Self::from_plane(
            Box::new(plane),
            (source_ip, peer_ip),
            (source_mac, peer_mac),
            (audio_port, video_port),
            vlan_tag,
            receives,
        ))
    }

    /// The transport over an already filtered capture plane.
    #[doc(hidden)]
    pub fn from_plane(
        plane: Box<dyn CapturePlane>,
        (source_ip, peer_ip): (Ipv4Addr, Ipv4Addr),
        (source_mac, peer_mac): ([u8; 6], [u8; 6]),
        (audio_port, video_port): (u16, u16),
        vlan_tag: Option<u16>,
        receives: [bool; 2],
    ) -> Self {
        Self {
            plane: Some(plane),
            source_ip,
            peer_ip,
            source_mac,
            peer_mac,
            audio_port,
            video_port,
            vlan_tag,
            receives,
            pending_audio: VecDeque::with_capacity(1),
            pending_video: VecDeque::with_capacity(1),
            audio_queue_depth: 1,
            video_queue_depth: 1,
            stats: TransportStats::default(),
            send_faults: Default::default(),
            receive_faults: Default::default(),
        }
    }

    /// Applies the negotiated L2/L3/L4 receive contract to a parsed frame.
    ///
    /// Captured bytes stay borrowed while parsing and peer admission runs.
    /// Malformed frames are counted without allocating an owned packet.
    fn receive_contract(&self) -> ReceiveContract {
        ReceiveContract {
            source_ip: self.source_ip,
            peer_ip: self.peer_ip,
            source_mac: self.source_mac,
            peer_mac: self.peer_mac,
            audio_port: self.audio_port,
            video_port: self.video_port,
            vlan_tag: self.vlan_tag,
            receives: self.receives,
        }
    }

    fn receive_parsed(
        contract: ReceiveContract,
        packet: BorrowedUdpPacket<'_>,
        observed: &mut TransportStats,
    ) -> Option<ReceivedDatagram> {
        if packet.source_port == 0 || packet.destination_port == 0 || packet.payload.is_empty() {
            observed.malformed_drops += 1;
            return None;
        }
        if packet.source_mac != contract.peer_mac
            || packet.destination_mac != contract.source_mac
            || packet.source_ip != contract.peer_ip
            || packet.destination_ip != contract.source_ip
            || packet.vlan_tag != contract.vlan_tag
        {
            observed.wrong_peer_drops += 1;
            return None;
        }
        let kind = if packet.source_port == contract.audio_port
            && packet.destination_port == contract.audio_port
        {
            MediaKind::Audio
        } else if packet.source_port == contract.video_port
            && packet.destination_port == contract.video_port
        {
            MediaKind::Video
        } else {
            observed.wrong_port_drops += 1;
            return None;
        };
        // The capture filter leaves this port out already.
        if !contract.receives[kind as usize] {
            observed.wrong_port_drops += 1;
            return None;
        }
        observed.received_datagrams += 1;
        observed.received_bytes += packet.payload.len() as u64;
        Some(ReceivedDatagram {
            kind,
            peer: SocketAddr::new(IpAddr::V4(packet.source_ip), packet.source_port),
            source_port: packet.source_port,
            payload: packet.payload.to_vec(),
        })
    }

    fn pending(&mut self, kind: MediaKind) -> &mut VecDeque<ReceivedDatagram> {
        match kind {
            MediaKind::Audio => &mut self.pending_audio,
            MediaKind::Video => &mut self.pending_video,
        }
    }

    pub fn set_queue_depths(&mut self, audio: usize, video: usize) -> Result<(), String> {
        if audio == 0 || video == 0 {
            return Err("media receive queue depths must be positive".into());
        }
        self.audio_queue_depth = audio;
        self.video_queue_depth = video;
        while self.pending_audio.len() > audio {
            self.pending_audio.pop_front();
            self.stats.queue_replacement_drops += 1;
        }
        while self.pending_video.len() > video {
            self.pending_video.pop_front();
            self.stats.queue_replacement_drops += 1;
        }
        Ok(())
    }

    fn retain_latest(&mut self, datagram: ReceivedDatagram) {
        let depth = match datagram.kind {
            MediaKind::Audio => self.audio_queue_depth,
            MediaKind::Video => self.video_queue_depth,
        };
        let replaced = {
            let queue = self.pending(datagram.kind);
            let replaced = (queue.len() >= depth) && queue.pop_front().is_some();
            queue.push_back(datagram);
            replaced
        };
        if replaced {
            self.stats.queue_replacement_drops += 1;
        }
    }

    /// Services one capture packet, yielding immediately to the other stream.
    /// Keeping fragment admission separate from frame freshness prevents a
    /// video burst from being overwritten while the caller polls for audio.
    pub fn receive_kind(&mut self, kind: MediaKind) -> Result<DatagramPoll, TransportError> {
        if let Some(datagram) = self.pending(kind).pop_front() {
            return Ok(DatagramPoll::Datagram(datagram));
        }
        let datagram = match self.poll()? {
            DatagramPoll::Datagram(datagram) => datagram,
            other => return Ok(other),
        };
        if datagram.kind == kind {
            return Ok(DatagramPoll::Datagram(datagram));
        }
        self.retain_latest(datagram);
        // Yield to the other stream: draining on would overwrite its one-frame queue.
        Ok(DatagramPoll::Empty)
    }

    fn poll(&mut self) -> Result<DatagramPoll, TransportError> {
        let plane = self.plane.as_ref().ok_or(TransportError::Closed)?;
        let contract = self.receive_contract();
        let mut observed = TransportStats::default();
        let mut inspect = |frame: &[u8], _: SystemTime| {
            let Some(packet) = parse_ethernet_ipv4_udp_frame_borrowed(frame) else {
                observed.malformed_drops += 1;
                return None;
            };
            Self::receive_parsed(contract, packet, &mut observed)
        };
        // A pcap failure carries no OS code; the timer ends a capture that stays down.
        let polled = plane
            .receive_with(&mut inspect)
            .map_err(TransportError::Transient);
        self.stats.merge_received(observed);
        self.receive_faults
            .absorb_receive(polled, &mut self.stats.transient_receive_errors)
    }
}

impl MediaTransport for NpcapMediaTransport {
    fn send(&mut self, kind: MediaKind, payload: &[u8]) -> Result<(), TransportError> {
        let port = match kind {
            MediaKind::Audio => self.audio_port,
            MediaKind::Video => self.video_port,
        };
        let frame = build_ethernet_ipv4_udp_frame(
            self.source_mac,
            self.peer_mac,
            self.source_ip,
            self.peer_ip,
            port,
            port,
            payload,
            self.vlan_tag,
        )
        .map_err(TransportError::Configuration)?;
        self.plane
            .as_ref()
            .ok_or(TransportError::Closed)?
            .send(&frame)
            .map_err(|error| {
                // A pcap failure carries no OS code; the timer ends a path that stays down.
                self.send_faults[kind as usize].classify(TransportError::Transient(error))
            })?;
        self.send_faults[kind as usize].clear();
        self.stats.sent_datagrams += 1;
        self.stats.sent_bytes += payload.len() as u64;
        Ok(())
    }

    fn receive(&mut self) -> Result<Option<ReceivedDatagram>, TransportError> {
        Ok(match self.poll()? {
            DatagramPoll::Datagram(datagram) => Some(datagram),
            DatagramPoll::Discarded | DatagramPoll::Empty => None,
        })
    }

    fn stats(&self) -> TransportStats {
        self.stats
    }

    fn stats_snapshot(&mut self) -> Result<TransportStats, TransportError> {
        if let Some(plane) = self.plane.as_ref() {
            self.stats.kernel_drops = plane
                .kernel_drop_snapshot()
                .map_err(TransportError::Npcap)?;
        }
        Ok(self.stats)
    }

    fn shutdown(&mut self) -> Result<(), TransportError> {
        if let Some(plane) = self.plane.take() {
            self.stats.kernel_drops = plane.finalize().map_err(TransportError::Npcap)?;
        }
        Ok(())
    }
}

#[cfg(test)]
#[path = "npcap/tests.rs"]
mod tests;
