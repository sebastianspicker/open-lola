//! Bounded device-inventory work kept off the Signal Desk update thread.

use super::{DeviceChoice, InventoryState};
use crate::audio::alsa::inventory_alsa_devices;
use crate::audio::portaudio::refresh_portaudio;
use crate::config::{AudioBackend, VideoBackend};
use crate::video::mediafoundation::{MfCamera, MfDeviceInfo};
use crate::video::v4l2::{V4l2Camera, V4l2DeviceInfo};

pub(crate) struct InventoryResult {
    pub(super) generation: u64,
    pub(super) fingerprint: u64,
    pub(super) audio: InventoryState,
    pub(super) video: InventoryState,
}

pub(super) fn collect(
    generation: u64,
    fingerprint: u64,
    audio_backend: AudioBackend,
    video_backend: VideoBackend,
) -> InventoryResult {
    InventoryResult {
        generation,
        fingerprint,
        audio: audio_devices(audio_backend),
        video: video_devices(video_backend),
    }
}

fn audio_devices(backend: AudioBackend) -> InventoryState {
    match backend {
        AudioBackend::Alsa => match inventory_alsa_devices() {
            Ok(devices) => InventoryState::Available(
                devices
                    .into_iter()
                    .filter(|device| device.name == "hw" || device.name.starts_with("hw:"))
                    .map(|device| DeviceChoice {
                        supports_input: device.supports_capture,
                        supports_output: device.supports_playback,
                        ..choice(
                            device.name.clone(),
                            device.description.unwrap_or(device.name),
                        )
                    })
                    .collect(),
            ),
            Err(error) => InventoryState::Error(error.to_string()),
        },
        AudioBackend::PortAudioAsio => {
            match refresh_portaudio().and_then(|library| library.devices()) {
                Ok(devices) => InventoryState::Available(
                    devices
                        .into_iter()
                        .map(|device| DeviceChoice {
                            supports_input: device.max_input_channels > 0,
                            supports_output: device.max_output_channels > 0,
                            ..choice(
                                device.name.clone(),
                                format!("{} · {} Hz", device.name, device.default_sample_rate),
                            )
                        })
                        .collect(),
                ),
                Err(error) => InventoryState::Error(format!("PortAudio/ASIO: {error}")),
            }
        }
        AudioBackend::Diagnostic => InventoryState::Available(vec![DeviceChoice {
            supports_output: true,
            ..choice(String::new(), "Built-in diagnostic signal".into())
        }]),
    }
}

/// An input device without formats; callers adjust what differs.
fn choice(id: String, label: String) -> DeviceChoice {
    DeviceChoice {
        id,
        label,
        supports_input: true,
        supports_output: false,
        formats: Vec::new(),
        unavailable: None,
        formats_error: None,
    }
}

/// V4L2 cameras; one that failed to probe is shown with its reason.
#[doc(hidden)]
pub fn v4l2_choices(devices: Vec<V4l2DeviceInfo>) -> Vec<DeviceChoice> {
    devices
        .into_iter()
        .map(|device| {
            let label = if device.card.is_empty() {
                device.device.clone()
            } else {
                format!("{} · {}", device.device, device.card)
            };
            DeviceChoice {
                formats: device
                    .formats
                    .into_iter()
                    .map(|format| format.pixel_format)
                    .collect(),
                unavailable: device.error,
                ..choice(device.device, label)
            }
        })
        .collect()
}

/// Media Foundation cameras; one that could not be described is shown with its
/// reason.
#[doc(hidden)]
pub fn media_foundation_choices(devices: Vec<MfDeviceInfo>) -> Vec<DeviceChoice> {
    devices
        .into_iter()
        .enumerate()
        .map(|(index, device)| {
            let mut formats: Vec<String> = Vec::new();
            for mode in &device.modes {
                let name = mode.subtype.to_string();
                if !formats.contains(&name) {
                    formats.push(name);
                }
            }
            let label = if device.name.is_empty() {
                format!("Camera {index}")
            } else {
                device.name
            };
            DeviceChoice {
                formats,
                unavailable: device.error,
                formats_error: device.modes_error,
                ..choice(device.symbolic_link, label)
            }
        })
        .collect()
}

fn video_devices(backend: VideoBackend) -> InventoryState {
    match backend {
        VideoBackend::V4l2 => match V4l2Camera::inventory() {
            Ok(devices) => InventoryState::Available(v4l2_choices(devices)),
            Err(error) => InventoryState::Error(error.to_string()),
        },
        VideoBackend::MediaFoundation => match MfCamera::inventory() {
            Ok(devices) => InventoryState::Available(media_foundation_choices(devices)),
            Err(error) => InventoryState::Error(error.to_string()),
        },
        VideoBackend::Diagnostic => InventoryState::Available(vec![choice(
            String::new(),
            "Built-in diagnostic camera".into(),
        )]),
        VideoBackend::Ximea => InventoryState::NotMeasured,
    }
}
