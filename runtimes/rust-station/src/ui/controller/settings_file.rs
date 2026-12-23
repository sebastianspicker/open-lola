//! Loading and saving the settings file named in the window.

use super::StationUIController;
use crate::config::{load_settings, save_settings};
use std::collections::BTreeSet;
use std::path::{Path, PathBuf};

#[derive(Default)]
pub(super) struct SettingsFiles {
    /// Files loaded from or saved to, which a save may overwrite.
    known: BTreeSet<PathBuf>,
    /// An unknown existing file that the next save to it replaces.
    replace_pending: Option<PathBuf>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SaveOutcome {
    Saved,
    /// Nothing was written: the file exists; saving again replaces it.
    ConfirmReplace,
}

impl StationUIController {
    /// Take every setting from `path`. A refused file changes nothing.
    pub fn load_settings_file(&mut self, path: &Path) -> Result<(), String> {
        self.check_settings_unlocked()?;
        let settings = load_settings(path).map_err(|error| error.to_string())?;
        self.settings = settings;
        self.sync_state_from_settings();
        self.store_active_tab();
        self.mark_settings_file(path);
        Ok(())
    }

    /// Validate what the window shows and write it to `path` atomically.
    pub fn save_settings_file(&mut self, path: &Path) -> Result<SaveOutcome, String> {
        self.check_settings_unlocked()?;
        self.set_settings_from_state();
        self.settings
            .validate()
            .map_err(|error| error.to_string())?;
        // A dangling link counts as existing: saving would replace it.
        let unknown = !self.settings_files.known.contains(path) && path.symlink_metadata().is_ok();
        if unknown && !self.replace_pending(path) {
            self.settings_files.replace_pending = Some(path.into());
            return Ok(SaveOutcome::ConfirmReplace);
        }
        save_settings(path, &self.settings).map_err(|error| error.to_string())?;
        self.mark_settings_file(path);
        Ok(SaveOutcome::Saved)
    }

    /// Note that `path` holds settings this window read or wrote.
    pub fn mark_settings_file(&mut self, path: &Path) {
        self.settings_files.known.insert(path.into());
        self.reset_replace();
    }

    pub fn replace_pending(&self, path: &Path) -> bool {
        self.settings_files.replace_pending.as_deref() == Some(path)
    }

    /// Forget a pending replacement, for example when the path is edited.
    pub fn reset_replace(&mut self) {
        self.settings_files.replace_pending = None;
    }

    fn check_settings_unlocked(&self) -> Result<(), String> {
        if self.settings_are_locked() {
            return Err("runtime settings are locked while a session is active".into());
        }
        Ok(())
    }
}
