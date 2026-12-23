//! Strict PortAudio/ASIO backend, probe, and shipping helpers.
//!
//! PortAudio is process-global and not thread-safe for concurrent LoadLibrary /
//! Pa_Initialize / FreeLibrary. The extracted modules retain its never-unloaded
//! singleton and serialize every entry point behind `pa_lock`.

use libloading::Library;
use serde_json::{json, Value};
use std::cell::UnsafeCell;
use std::ffi::CStr;
use std::hint::spin_loop;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use thiserror::Error;

mod asio;
mod callback;
mod com;
#[cfg(test)]
mod device_tests;
mod devices;
mod ffi;
mod policy;
mod strict;

#[doc(hidden)]
pub use callback::mix_pcm_saturating;
pub use callback::PortAudioCallbackStats;
pub use devices::{load_portaudio, probe_portaudio, refresh_portaudio};
pub use devices::{
    AudioBackendInfo, PortAudioConfig, PortAudioDeviceInfo, PortAudioDeviceSelector,
    PortAudioError, PortAudioLibrary, PortAudioResult, PortAudioTransferMode,
};
#[doc(hidden)]
pub use policy::{
    capture_backlog_limit, ring_blocks_for_latency, suggested_latency_seconds, CaptureBacklogLimit,
    PaLifecycle,
};
pub use strict::{open_portaudio_strict, PortAudioLatency, StrictPortAudio};
