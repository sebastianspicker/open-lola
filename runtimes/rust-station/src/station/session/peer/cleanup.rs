//! The listener's one owner of the terminal controls.

use super::super::control::{build_session_control, send_control_datagram};
use super::super::SessionResult;
use crate::config::StationSettings;
use crate::net::Udp;
use crate::protocol::{MESG_DISCONNECT, MESG_STOP_AUDIO_SIGNAL};
use crate::station::bounded::push_bounded;
use crate::station::sync::lock_unpoison;
use std::net::SocketAddr;
use std::sync::{Arc, Mutex};

/// Sends the responder's terminal controls once QUICKCONN_ACK has been sent,
/// at the latest when it is dropped, so no later failure leaves the peer
/// streaming. It deliberately keeps send failures as warnings: cancellation or
/// a finite-stream failure remains the primary outcome.
pub(super) struct ListenerControlCleanup<'a> {
    settings: &'a StationSettings,
    control_socket: &'a Udp,
    control_peer: SocketAddr,
    shared: &'a Arc<Mutex<SessionResult>>,
    finalized: bool,
}

impl<'a> ListenerControlCleanup<'a> {
    pub(super) fn new(
        settings: &'a StationSettings,
        control_socket: &'a Udp,
        control_peer: SocketAddr,
        shared: &'a Arc<Mutex<SessionResult>>,
    ) -> Self {
        Self {
            settings,
            control_socket,
            control_peer,
            shared,
            finalized: false,
        }
    }

    /// The peer ended the session itself, or there is nobody to tell.
    pub(super) fn disarm(&mut self) {
        self.finalized = true;
    }

    pub(super) fn finalize(&mut self) {
        if self.finalized {
            return;
        }
        self.finalized = true;
        let settings = self.settings;
        for (kind, message_name) in [
            (MESG_STOP_AUDIO_SIGNAL, "/MESG_STOP_AUDIO_SIGNAL"),
            (MESG_DISCONNECT, "/MESG_DISCONNECT"),
        ] {
            let send = build_session_control(
                settings,
                kind,
                &settings.network.local_ip,
                &settings.network.remote_ip,
                "",
                None,
            )
            .map_err(|error| error.to_string())
            .and_then(|message| {
                send_control_datagram(self.control_socket, &message, self.control_peer)
                    .map_err(|error| error.to_string())
            });
            let mut result = lock_unpoison(self.shared);
            match send {
                Ok(()) => push_bounded(&mut result.messages_sent, message_name.into()),
                Err(error) => result
                    .cleanup_warnings
                    .push(format!("listener {message_name}: {error}")),
            }
        }
    }
}

impl Drop for ListenerControlCleanup<'_> {
    fn drop(&mut self) {
        self.finalize();
    }
}
