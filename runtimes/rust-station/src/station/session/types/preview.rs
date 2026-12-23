//! Latest local and received picture, handed from the media thread to a viewer.
//!
//! The media thread only copies a picture, and only once the last one was read;
//! a grayscale picture is expanded to RGB on the reader's thread.

use crate::station::sync::lock_unpoison;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

static NEXT_PREVIEW_GENERATION: AtomicU64 = AtomicU64::new(1);

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VideoPreview {
    pub width: u32,
    pub height: u32,
    pub rgb: Vec<u8>,
}

#[derive(Debug, Clone)]
pub(crate) struct SharedVideoPreview {
    pub(crate) width: u32,
    pub(crate) height: u32,
    pub(crate) rgb: Arc<Vec<u8>>,
    #[cfg(any(feature = "gui", test))]
    pub(crate) generation: u64,
}

#[cfg(any(feature = "gui", test))]
#[derive(Debug, Clone)]
pub(crate) enum VideoPreviewUpdate {
    Changed(SharedVideoPreview),
    Unchanged,
    Empty,
}

#[derive(Debug, Clone)]
pub(super) struct PreviewFrame {
    width: u32,
    height: u32,
    pixels: Arc<Vec<u8>>,
    /// One byte per pixel, not yet expanded.
    gray: bool,
    unread: bool,
    generation: u64,
}

pub(super) type PreviewSlot = Arc<Mutex<Option<PreviewFrame>>>;

/// Stores a copy of an RGB24 or one-byte-per-pixel picture, unless the last one
/// still waits for its reader.
pub(super) fn publish(slot: &PreviewSlot, width: u32, height: u32, pixels: &[u8], format: &str) {
    if lock_unpoison(slot)
        .as_ref()
        .is_some_and(|frame| frame.unread)
    {
        return;
    }
    let rgb = format.eq_ignore_ascii_case("RGB") || format.eq_ignore_ascii_case("RGB24");
    let expected = (width as usize)
        .saturating_mul(height as usize)
        .saturating_mul(if rgb { 3 } else { 1 });
    let Some(pixels) = pixels.get(..expected) else {
        return;
    };
    let frame = PreviewFrame {
        width,
        height,
        pixels: Arc::new(pixels.to_vec()),
        gray: !rgb,
        unread: true,
        generation: NEXT_PREVIEW_GENERATION.fetch_add(1, Ordering::Relaxed),
    };
    *lock_unpoison(slot) = Some(frame);
}

/// Takes the latest picture as RGB24, without holding the slot while expanding.
fn read(slot: &PreviewSlot) -> Option<SharedVideoPreview> {
    let mut frame = {
        let mut latest = lock_unpoison(slot);
        let frame = latest.as_mut()?;
        frame.unread = false;
        frame.clone()
    };
    if frame.gray {
        let mut rgb = vec![0u8; frame.pixels.len() * 3];
        for (triple, value) in rgb.as_chunks_mut::<3>().0.iter_mut().zip(&*frame.pixels) {
            triple.fill(*value);
        }
        frame.pixels = Arc::new(rgb);
        // Kept for the next reader, unless a newer picture has arrived.
        if let Some(latest) = lock_unpoison(slot)
            .as_mut()
            .filter(|latest| latest.generation == frame.generation)
        {
            latest.pixels = Arc::clone(&frame.pixels);
            latest.gray = false;
        }
    }
    Some(SharedVideoPreview {
        width: frame.width,
        height: frame.height,
        rgb: frame.pixels,
        #[cfg(any(feature = "gui", test))]
        generation: frame.generation,
    })
}

pub(super) fn latest(slot: &PreviewSlot) -> Option<VideoPreview> {
    read(slot).map(|preview| VideoPreview {
        width: preview.width,
        height: preview.height,
        rgb: preview.rgb.to_vec(),
    })
}

#[cfg(any(feature = "gui", test))]
pub(super) fn update(slot: &PreviewSlot, generation: Option<u64>) -> VideoPreviewUpdate {
    let shown = lock_unpoison(slot)
        .as_ref()
        .is_some_and(|frame| generation == Some(frame.generation));
    if shown {
        return VideoPreviewUpdate::Unchanged;
    }
    read(slot).map_or(VideoPreviewUpdate::Empty, VideoPreviewUpdate::Changed)
}
