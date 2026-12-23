//! Interactive station GUI (egui) fully wired to StationUIController.
//!
//! Every control panel binds to the real controller / session path — no decorative
//! placeholder widgets. Headless path is `StationUIController::run_headless` via CLI.
//!
//! Blocking compatibility calls remain available to headless callers. Egui uses
//! explicit asynchronous Check, Connect, Listen, and Stop commands.

use crate::config::StationSettings;
use crate::station::recording_worker::FINALIZE_BOUND;
use crate::ui::controller::{DeskSection, StationUIController};
use eframe::egui;
use eframe::egui::TextureHandle;
use std::path::PathBuf;

mod controls;
mod model;
mod settings;
mod status;
mod workflow;

/// Launch interactive station window. Blocks until closed. The window closes (and the
/// live session stops cleanly) once `is_interrupted` reports a Ctrl-C.
/// `settings_path` names the file `settings` came from.
pub fn run_interactive_ui(
    settings: StationSettings,
    settings_path: Option<PathBuf>,
    is_interrupted: fn() -> bool,
) -> Result<(), String> {
    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_inner_size([1280.0, 800.0])
            .with_title("rusty-lola station"),
        ..Default::default()
    };
    eframe::run_native(
        "rusty-lola",
        options,
        Box::new(move |_cc| {
            let mut app = StationApp::new(settings, settings_path);
            app.is_interrupted = is_interrupted;
            Ok(Box::new(app))
        }),
    )
    .map_err(|e| format!("GUI error: {e}"))
}

/// Where the displayed preview texture came from.
#[derive(Clone, Copy, PartialEq, Eq)]
enum PreviewSource {
    /// Video received from the peer.
    Remote,
    /// Local capture; the peer's video has not been received.
    Local,
    /// Locally generated placeholder or SMPTE test signal.
    Synthetic { test_signal: bool },
}

/// Only what is not a setting; settings live in the controller.
struct StationApp {
    controller: StationUIController,
    chat_input: String,
    /// The settings file field of the Setup page.
    settings_path: String,
    log: Vec<String>,
    show_settings: bool,
    timeout: f32,
    bw_mbps: f64,
    // Preview texture (software / SMPTE when test signals active)
    preview_tex: Option<TextureHandle>,
    preview_is_live: bool,
    preview_source: PreviewSource,
    preview_generation: Option<u64>,
    preview_w: u32,
    preview_h: u32,
    section: DeskSection,
    is_interrupted: fn() -> bool,
}

/// Longest the window close waits for the session to disconnect and finish recordings:
/// the recorder's finalize bound plus the capture join (2 s) and a second to disconnect.
const EXIT_STOP_TIMEOUT: std::time::Duration =
    std::time::Duration::from_secs(FINALIZE_BOUND.as_secs() + 3);

impl eframe::App for StationApp {
    fn on_exit(&mut self) {
        // Asked first: afterwards no session is running.
        let folder = self.controller.recording_folder();
        if !self.controller.stop_and_wait(EXIT_STOP_TIMEOUT) {
            let recording = folder.map_or_else(String::new, |folder| {
                format!("; the recording in {} may be incomplete", folder.display())
            });
            eprintln!("warning: the session did not stop in time{recording}");
        }
    }

    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        if (self.is_interrupted)() {
            ui.ctx().send_viewport_cmd(egui::ViewportCommand::Close);
        }
        self.prepare_frame(ui.ctx());
        self.render_header(ui);
        self.render_action_bar(ui);
        if self.section == DeskSection::Session {
            self.render_controls(ui);
        }
        self.render_status(ui);
    }
}

impl StationApp {
    fn prepare_frame(&mut self, ctx: &egui::Context) {
        self.refresh_live_status();
        self.controller.poll_device_inventory();
        self.update_preview(ctx);
        // Poll for Ctrl-C while idle.
        ctx.request_repaint_after(std::time::Duration::from_millis(200));
        if self.controller.live_running()
            || self.controller.check_pending()
            || self.controller.device_inventory_pending()
            || self.controller.get_state().test_signal_active
        {
            ctx.request_repaint_after(std::time::Duration::from_millis(100));
        }
    }
}
