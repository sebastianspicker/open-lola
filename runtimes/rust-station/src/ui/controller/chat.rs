//! The controller's one chat history and what happens to a typed message.

use super::{printable, StationUIController};
use crate::station::bounded::push_bounded;
use crate::station::runtime::validate_control_command;
use crate::station::session::check_queued_control;

const MAX_CHAT_CHARS: usize = 256;
const SENT: &str = "sent";
const RECEIVED: &str = "received";
/// Typed while no session ran, or not sent by the last one.
const KEPT: &str = "next start";
const NOT_SENT: &str = "not sent";

/// Where an accepted chat message went.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ChatDelivery {
    /// Queued for the running session.
    Sent,
    /// Kept for the next start; only the latest such message is kept.
    Kept,
}

impl StationUIController {
    /// Send `text` to the running session, or keep it for the next start. Text
    /// that a session could not send is refused and changes nothing.
    pub fn send_chat(&mut self, text: &str) -> Result<ChatDelivery, String> {
        let text = text.trim();
        self.set_settings_from_state();
        let command = format!("chat:{text}");
        validate_control_command(&command).map_err(|error| error.to_string())?;
        let delivery = if self.live.is_running() {
            self.live.send_chat(text)?;
            self.add_chat(SENT, text);
            ChatDelivery::Sent
        } else {
            check_queued_control(&self.settings, &command).map_err(|error| error.to_string())?;
            if let Some(replaced) = self.unsent_chat.replace(text.into()) {
                self.remove_kept_entry(&replaced);
            }
            self.add_chat(KEPT, text);
            ChatDelivery::Kept
        };
        self.state.chat_text = text.into();
        Ok(delivery)
    }

    /// The kept message, now handed to a starting session.
    pub(super) fn take_kept_chat(&mut self) -> Option<String> {
        let chat = self.unsent_chat.take()?;
        self.remove_kept_entry(&chat);
        self.add_chat(SENT, &chat);
        Some(chat)
    }

    pub(super) fn send_kept_chat(&mut self, chat: String) {
        if let Err(error) = self.live.send_chat(&chat) {
            self.notices.push(format!("chat not sent: {error}"));
        }
    }

    /// What an ended session never sent: the latest waits for the next start, unless
    /// a newer message does, and none stays listed as sent.
    pub(super) fn keep_unsent_chat(&mut self) {
        let unsent = self.live.take_unsent_chat();
        let last = unsent.len().saturating_sub(1);
        for (index, text) in unsent.into_iter().enumerate() {
            let keeps = index == last && self.unsent_chat.is_none();
            let sent = entry(SENT, &text);
            let line = self.state.last_chat.iter_mut().rfind(|line| **line == sent);
            if let Some(line) = line {
                *line = entry(if keeps { KEPT } else { NOT_SENT }, &text);
            }
            if keeps {
                self.unsent_chat = Some(text);
            }
        }
    }

    /// Peer text is untrusted: it is cleaned and cut before it is kept.
    pub(super) fn record_received_chat(&mut self, text: &str) {
        self.add_chat(RECEIVED, text);
    }

    fn add_chat(&mut self, mark: &str, text: &str) {
        push_bounded(&mut self.state.last_chat, entry(mark, text));
    }

    fn remove_kept_entry(&mut self, text: &str) {
        let kept = entry(KEPT, text);
        if let Some(index) = self.state.last_chat.iter().rposition(|line| *line == kept) {
            self.state.last_chat.remove(index);
        }
    }
}

fn entry(mark: &str, text: &str) -> String {
    format!("{mark}: {}", printable(text, MAX_CHAT_CHARS))
}
