//! The GUI's view of the session pictures.

#[cfg(any(feature = "gui", test))]
use super::SessionRuntime;
#[cfg(any(feature = "gui", test))]
use crate::station::session::VideoPreviewUpdate;
#[cfg(any(feature = "gui", test))]
use crate::station::sync::lock_unpoison;

#[cfg(any(feature = "gui", test))]
impl SessionRuntime {
    /// Keeps pictures for the sessions started from now on.
    #[cfg(feature = "gui")]
    pub(crate) fn enable_preview(&self) {
        let (lock, _) = &*self.inner;
        lock_unpoison(lock).preview_enabled = true;
    }

    #[cfg(feature = "gui")]
    pub(crate) fn latest_local_video_update(&self, generation: Option<u64>) -> VideoPreviewUpdate {
        let (lock, _) = &*self.inner;
        lock_unpoison(lock)
            .session_control
            .as_ref()
            .map_or(VideoPreviewUpdate::Empty, |control| {
                control.latest_local_video_update(generation)
            })
    }

    pub(crate) fn latest_video_update(&self, generation: Option<u64>) -> VideoPreviewUpdate {
        let (lock, _) = &*self.inner;
        lock_unpoison(lock)
            .session_control
            .as_ref()
            .map_or(VideoPreviewUpdate::Empty, |control| {
                control.latest_video_update(generation)
            })
    }
}
