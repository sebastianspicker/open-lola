use std::net::SocketAddr;
use std::time::{Duration, Instant};
use thiserror::Error;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MediaKind {
    Audio,
    Video,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReceivedDatagram {
    pub kind: MediaKind,
    pub peer: SocketAddr,
    pub source_port: u16,
    pub payload: Vec<u8>,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct TransportStats {
    pub sent_datagrams: u64,
    pub received_datagrams: u64,
    pub sent_bytes: u64,
    pub received_bytes: u64,
    pub malformed_drops: u64,
    pub wrong_peer_drops: u64,
    pub wrong_port_drops: u64,
    pub kernel_drops: u64,
    pub backpressure_drops: u64,
    pub queue_replacement_drops: u64,
    /// Receive errors that carry no datagram, such as a Windows ICMP
    /// port-unreachable surfacing as `ConnectionReset`.
    pub transient_receive_errors: u64,
}

impl TransportStats {
    pub(crate) fn merge_received(&mut self, observed: Self) {
        self.received_datagrams += observed.received_datagrams;
        self.received_bytes += observed.received_bytes;
        self.malformed_drops += observed.malformed_drops;
        self.wrong_peer_drops += observed.wrong_peer_drops;
        self.wrong_port_drops += observed.wrong_port_drops;
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum TransportError {
    #[error("media transport would block")]
    WouldBlock,
    #[error("media transport timed out")]
    Timeout,
    #[error("media transport is shut down")]
    Closed,
    #[error("invalid media transport configuration: {0}")]
    Configuration(String),
    #[error("media transport I/O: {0}")]
    Io(String),
    #[error("Npcap: {0}")]
    Npcap(String),
    #[error("media transport backpressure: {0}")]
    Backpressure(String),
    /// A fault expected to clear by itself (no buffers, no route yet, refused by
    /// a peer that is restarting). A datagram being sent is dropped.
    #[error("media transport transient fault: {0}")]
    Transient(String),
}

impl TransportError {
    pub(crate) fn from_io(error: std::io::Error) -> Self {
        match error.kind() {
            std::io::ErrorKind::WouldBlock => Self::WouldBlock,
            std::io::ErrorKind::TimedOut => Self::Timeout,
            _ if error.raw_os_error().is_some_and(is_transient_os_error) => {
                Self::Transient(error.to_string())
            }
            _ => Self::Io(error.to_string()),
        }
    }
}

/// How long sends, or receives, may keep failing with a transient fault before
/// the fault is treated as a dead path rather than a passing one.
const SUSTAINED_FAULT_LIMIT: Duration = Duration::from_secs(2);

/// A transient fault costs one datagram, or one empty poll, until it has
/// persisted for `SUSTAINED_FAULT_LIMIT` without a single success; a path that
/// stays down (firewall deny, dead route) then fails the session instead of
/// silently dropping all media.
#[derive(Debug, Default)]
pub(crate) struct FaultTimer {
    /// When the current run of consecutive transient faults began.
    since: Option<Instant>,
}

impl FaultTimer {
    pub(crate) fn classify(&mut self, error: TransportError) -> TransportError {
        self.classify_as("sends", error)
    }

    /// The receive side of `classify`: a transient fault is counted in `faults`
    /// and reads as an empty socket, and a poll that works ends the run.
    pub(crate) fn absorb_receive(
        &mut self,
        received: Result<DatagramPoll, TransportError>,
        faults: &mut u64,
    ) -> Result<DatagramPoll, TransportError> {
        match received {
            Ok(poll) => {
                self.clear();
                Ok(poll)
            }
            Err(error @ TransportError::Transient(_)) => {
                *faults += 1;
                match self.classify_as("receives", error) {
                    TransportError::Transient(_) => Ok(DatagramPoll::Empty),
                    lasting => Err(lasting),
                }
            }
            Err(error) => Err(error),
        }
    }

    fn classify_as(&mut self, direction: &str, error: TransportError) -> TransportError {
        let TransportError::Transient(detail) = &error else {
            return error;
        };
        let since = *self.since.get_or_insert_with(Instant::now);
        if since.elapsed() >= SUSTAINED_FAULT_LIMIT {
            return TransportError::Io(format!(
                "media {direction} have failed for {SUSTAINED_FAULT_LIMIT:?}: {detail}"
            ));
        }
        error
    }

    pub(crate) fn clear(&mut self) {
        self.since = None;
    }
}

/// Raw OS errors that media treats as a passing fault instead of a failed
/// session: ENOBUFS, EHOSTUNREACH, ENETUNREACH, ENETDOWN, EHOSTDOWN,
/// ECONNREFUSED, ECONNRESET, EPERM and EINTR.
#[cfg(unix)]
pub(crate) fn is_transient_os_error(code: i32) -> bool {
    [
        libc::ENOBUFS,
        libc::EHOSTUNREACH,
        libc::ENETUNREACH,
        libc::ENETDOWN,
        libc::EHOSTDOWN,
        libc::ECONNREFUSED,
        libc::ECONNRESET,
        libc::EPERM,
        libc::EINTR,
    ]
    .contains(&code)
}

/// Winsock equivalents (WSAEINTR, WSAENETDOWN, WSAENETUNREACH, WSAECONNRESET,
/// WSAENOBUFS, WSAECONNREFUSED, WSAEHOSTDOWN, WSAEHOSTUNREACH, WSAEACCES,
/// WSAENETRESET).
#[cfg(windows)]
pub(crate) fn is_transient_os_error(code: i32) -> bool {
    [
        10004, 10050, 10051, 10052, 10054, 10055, 10061, 10064, 10065, 10013,
    ]
    .contains(&code)
}

#[cfg(not(any(unix, windows)))]
pub(crate) fn is_transient_os_error(_code: i32) -> bool {
    false
}

/// Result of polling one media socket. `Discarded` means a datagram was read
/// but rejected by the peer/port/size classifier, so more may still be queued.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DatagramPoll {
    Datagram(ReceivedDatagram),
    Discarded,
    Empty,
}

pub trait MediaTransport {
    fn send(&mut self, kind: MediaKind, payload: &[u8]) -> Result<(), TransportError>;
    fn receive(&mut self) -> Result<Option<ReceivedDatagram>, TransportError>;
    fn stats(&self) -> TransportStats;
    /// Refreshes any fallible native counters for an explicit report.
    ///
    /// Pure software transports inherit the cached snapshot. Native transports
    /// override this so an unavailable reporting source stays an explicit
    /// error without adding work to each receive poll.
    fn stats_snapshot(&mut self) -> Result<TransportStats, TransportError> {
        Ok(self.stats())
    }
    fn shutdown(&mut self) -> Result<(), TransportError>;
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn transient_os_errors_are_drops_and_others_stay_io_errors() {
        #[cfg(unix)]
        {
            for code in [
                libc::ENOBUFS,
                libc::EHOSTUNREACH,
                libc::ENETUNREACH,
                libc::ENETDOWN,
                libc::EHOSTDOWN,
                libc::ECONNREFUSED,
                libc::ECONNRESET,
                libc::EPERM,
                libc::EINTR,
            ] {
                let error = TransportError::from_io(std::io::Error::from_raw_os_error(code));
                assert!(matches!(error, TransportError::Transient(_)), "{code}");
            }
            let fatal = TransportError::from_io(std::io::Error::from_raw_os_error(libc::EBADF));
            assert!(matches!(fatal, TransportError::Io(_)));
        }
        assert_eq!(
            TransportError::from_io(std::io::ErrorKind::WouldBlock.into()),
            TransportError::WouldBlock
        );
        assert!(matches!(
            TransportError::from_io(std::io::Error::other("custom")),
            TransportError::Io(_)
        ));
    }
}
