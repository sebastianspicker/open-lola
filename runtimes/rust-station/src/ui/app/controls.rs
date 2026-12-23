//! Interactive controls and their controller event handlers.

use super::StationApp;
use crate::ui::controller::{
    ChatDelivery, ControllerCommand, StationUIController, DEFAULT_RECORD_DIR,
};
use eframe::egui;

impl StationApp {
    pub(super) fn render_controls(&mut self, ui: &mut egui::Ui) {
        let connected = self.controller.live_running() || self.controller.check_pending();
        egui::Panel::left("controls")
            .default_size(340.0)
            .show(ui, |ui| {
                egui::ScrollArea::vertical().show(ui, |ui| {
                    self.connection_panel(ui, connected);
                    self.sessions_panel(ui);
                    self.stream_toggles_panel(ui, connected);
                    self.record_chat_panel(ui, connected);
                    self.productivity_panel(ui, connected);
                    self.settings_toggle(ui);
                });
            });
    }

    fn connection_panel(&mut self, ui: &mut egui::Ui, connected: bool) {
        ui.heading("Connection");
        self.ip_fields(ui, connected);
        self.peer_mode_selector(ui);
        ui.horizontal_wrapped(|ui| {
            self.check_button(ui, connected);
        });
    }

    fn ip_fields(&mut self, ui: &mut egui::Ui, connected: bool) {
        let state = self.controller.state_mut();
        ui.horizontal(|ui| {
            ui.label("Remote IP");
            ui.add_enabled(!connected, egui::TextEdit::singleline(&mut state.remote_ip));
        });
        ui.horizontal(|ui| {
            ui.label("Local IP");
            ui.add_enabled(!connected, egui::TextEdit::singleline(&mut state.local_ip));
        });
    }

    fn peer_mode_selector(&mut self, ui: &mut egui::Ui) {
        let mut peer_mode = self.controller.get_state().peer_mode.clone();
        ui.horizontal(|ui| {
            ui.label("Peer role");
            egui::ComboBox::from_id_salt("peer_mode")
                .selected_text(&peer_mode)
                .show_ui(ui, |ui| {
                    ui.selectable_value(&mut peer_mode, "remote".into(), "Remote");
                    ui.selectable_value(&mut peer_mode, "listen".into(), "Listen");
                    ui.selectable_value(&mut peer_mode, "loopback".into(), "Loopback (diagnostic)");
                });
        });
        if peer_mode != self.controller.get_state().peer_mode {
            if let Err(error) = self.controller.set_peer_mode(&peer_mode) {
                self.push_log(format!("peer role rejected: {error}"));
            }
        }
    }

    fn check_button(&mut self, ui: &mut egui::Ui, connected: bool) {
        if ui
            .add_enabled(!connected, egui::Button::new("Check control"))
            .clicked()
        {
            let result = self
                .controller
                .execute_command(ControllerCommand::CheckControl {
                    timeout: self.timeout as f64,
                });
            self.push_log(result.message);
        }
    }

    fn sessions_panel(&mut self, ui: &mut egui::Ui) {
        ui.separator();
        ui.heading("Sessions");
        let unlocked = !self.controller.settings_are_locked();
        ui.horizontal(|ui| {
            for tab_id in 1i32..=2 {
                let button = egui::Button::new(format!("Tab {tab_id}"));
                if ui.add_enabled(unlocked, button).clicked() {
                    let selected = self
                        .controller
                        .select_tab(tab_id)
                        .and_then(|_| self.controller.enable_tab(tab_id, true));
                    match selected {
                        Ok(()) => self.push_log(format!("selected tab {tab_id}")),
                        Err(error) => self.push_log(format!("tab {tab_id} rejected: {error}")),
                    }
                }
            }
        });
        ui.label(format!(
            "active SID={}",
            self.controller.get_state().session_id
        ));
    }

    fn stream_toggles_panel(&mut self, ui: &mut egui::Ui, connected: bool) {
        ui.separator();
        ui.heading("Stream toggles");
        ui.horizontal(|ui| {
            self.stream_toggle(ui, connected, "tx", "video", "TX V");
            self.stream_toggle(ui, connected, "tx", "audio", "TX A");
            self.stream_toggle(ui, connected, "rx", "video", "RX V");
            self.stream_toggle(ui, connected, "rx", "audio", "RX A");
        });
    }

    fn stream_toggle(
        &mut self,
        ui: &mut egui::Ui,
        connected: bool,
        direction: &str,
        media: &str,
        label: &str,
    ) {
        let toggles = &self.controller.get_state().stream_toggles;
        let mut value = *toggles
            .get(&format!("{direction}_{media}"))
            .unwrap_or(&true);
        if ui
            .add_enabled(!connected, egui::Checkbox::new(&mut value, label))
            .changed()
        {
            if let Err(error) = self.controller.set_stream_toggle(direction, media, value) {
                self.push_log(format!("stream toggle rejected: {error}"));
            }
        }
    }

    fn record_chat_panel(&mut self, ui: &mut egui::Ui, connected: bool) {
        ui.separator();
        ui.heading("Record / Chat");
        ui.horizontal(|ui| {
            ui.label("path");
            let path = &mut self.controller.state_mut().record_path;
            ui.add_enabled(
                !connected,
                egui::TextEdit::singleline(path).hint_text(DEFAULT_RECORD_DIR),
            );
        });
        self.record_toggle(ui, connected);
        self.chat_controls(ui);
        ui.label(format!(
            "chat history: {}",
            self.controller.get_state().last_chat.join(" | ")
        ));
    }

    fn record_toggle(&mut self, ui: &mut egui::Ui, connected: bool) {
        let enabled = &mut self.controller.state_mut().record_enabled;
        if ui
            .add_enabled(!connected, egui::Checkbox::new(enabled, "Record"))
            .changed()
        {
            let record = self.controller.get_state().record_enabled;
            self.push_log(format!("record={record}"));
        }
        if let Some(folder) = self.controller.recording_folder() {
            ui.label(format!("recording into {}", folder.display()));
        }
    }

    fn chat_controls(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            ui.text_edit_singleline(&mut self.chat_input);
            if ui.button("Send chat").clicked() {
                match self.controller.send_chat(&self.chat_input) {
                    Ok(delivery) => {
                        self.push_log(match delivery {
                            ChatDelivery::Sent => "chat sent",
                            ChatDelivery::Kept => {
                                "chat kept for the next start (only the latest is kept)"
                            }
                        });
                        self.chat_input.clear();
                    }
                    Err(error) => self.push_log(format!("chat not sent: {error}")),
                }
            }
        });
    }

    fn productivity_panel(&mut self, ui: &mut egui::Ui, connected: bool) {
        ui.separator();
        ui.heading("Productivity");
        self.audio_level_control(ui, connected);
        self.camera_control(ui, connected);
        self.performance_controls(ui);
        self.test_signal_controls(ui, connected);
    }

    fn audio_level_control(&mut self, ui: &mut egui::Ui, connected: bool) {
        ui.horizontal(|ui| {
            ui.label("TX audio level");
            let level = &mut self.controller.state_mut().tx_audio_level;
            ui.add_enabled(!connected, egui::Slider::new(level, 1..=2));
        });
    }

    fn camera_control(&mut self, ui: &mut egui::Ui, connected: bool) {
        ui.horizontal(|ui| {
            ui.label("Camera #");
            let index = &mut self.controller.state_mut().local_camera_index;
            if ui
                .add_enabled(!connected, egui::Slider::new(index, 0..=3))
                .changed()
            {
                let index = self.controller.get_state().local_camera_index;
                self.push_log(format!("camera_index={index}"));
            }
        });
    }

    fn performance_controls(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            if ui.button("Refresh BW").clicked() {
                self.refresh_bandwidth();
                self.push_log(format!("bw={:.3} Mbps", self.bw_mbps));
            }
            self.priority_button(ui, "Priority high", "high");
            self.priority_button(ui, "Priority normal", "normal");
        });
    }

    /// The estimate follows what the window shows, not the last Ready.
    pub(super) fn refresh_bandwidth(&mut self) {
        self.controller.set_settings_from_state();
        self.bw_mbps = self.controller.estimate_bandwidth();
    }

    fn priority_button(&mut self, ui: &mut egui::Ui, label: &str, level: &str) {
        let supported = StationUIController::priority_supported();
        if ui
            .add_enabled(supported, egui::Button::new(label))
            .on_disabled_hover_text("unsupported on this system")
            .clicked()
        {
            let applied = self.controller.set_process_priority_level(level);
            self.push_log(format!("priority={applied}"));
        }
    }

    fn test_signal_controls(&mut self, ui: &mut egui::Ui, connected: bool) {
        ui.horizontal(|ui| {
            if ui
                .add_enabled(!connected, egui::Button::new("Test signals ON"))
                .clicked()
            {
                let result = self.controller.start_test_signals(true);
                self.push_log(format!(
                    "test signals configured={}",
                    result
                        .get("ok")
                        .and_then(|value| value.as_bool())
                        .unwrap_or(false)
                ));
            }
            if ui
                .add_enabled(!connected, egui::Button::new("Test signals OFF"))
                .clicked()
            {
                let _ = self.controller.stop_test_signals();
                self.push_log("test signals off");
            }
        });
    }

    fn settings_toggle(&mut self, ui: &mut egui::Ui) {
        ui.separator();
        if ui
            .add_enabled(
                !self.controller.settings_are_locked(),
                egui::Button::new("Settings…"),
            )
            .clicked()
        {
            self.show_settings = !self.show_settings;
        }
        if self.show_settings {
            self.settings_panel(ui);
        }
    }
}
