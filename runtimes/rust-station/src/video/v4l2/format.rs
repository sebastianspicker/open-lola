//! The native pixel formats capture accepts, and their names and sizes.

use super::{V4l2Error, V4l2Result};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum NativeFormat {
    Rgb24,
    Bgr24,
    Yuyv,
    Gray8,
    Mjpeg,
}

impl NativeFormat {
    pub(super) fn parse(value: &str) -> V4l2Result<Self> {
        match value.trim().to_ascii_uppercase().as_str() {
            "RGB" | "RGB24" | "RGB3" => Ok(Self::Rgb24),
            "BGR" | "BGR24" | "BGR3" => Ok(Self::Bgr24),
            "YUYV" | "YUY2" => Ok(Self::Yuyv),
            "MONO8" | "GRAY8" | "GREY" => Ok(Self::Gray8),
            "MJPEG" | "MJPG" => Ok(Self::Mjpeg),
            _ => Err(V4l2Error::UnsupportedPixelFormat(value.into())),
        }
    }

    #[cfg(target_os = "linux")]
    pub(super) fn fourcc(self) -> u32 {
        match self {
            Self::Rgb24 => fourcc(*b"RGB3"),
            Self::Bgr24 => fourcc(*b"BGR3"),
            Self::Yuyv => fourcc(*b"YUYV"),
            Self::Gray8 => fourcc(*b"GREY"),
            Self::Mjpeg => fourcc(*b"MJPG"),
        }
    }

    #[cfg(target_os = "linux")]
    pub(super) fn fourcc_name(self) -> &'static str {
        match self {
            Self::Rgb24 => "RGB3",
            Self::Bgr24 => "BGR3",
            Self::Yuyv => "YUYV",
            Self::Gray8 => "GREY",
            Self::Mjpeg => "MJPG",
        }
    }

    pub(super) fn minimum_row_bytes(self, width: u32) -> V4l2Result<usize> {
        if self == Self::Mjpeg {
            return Ok(0);
        }
        if self == Self::Yuyv && !width.is_multiple_of(2) {
            return Err(V4l2Error::InvalidConfig(
                "YUYV capture requires an even width".into(),
            ));
        }
        let channels = match self {
            Self::Rgb24 | Self::Bgr24 => 3,
            Self::Yuyv => 2,
            Self::Gray8 => 1,
            Self::Mjpeg => unreachable!(),
        };
        (width as usize)
            .checked_mul(channels)
            .ok_or_else(|| V4l2Error::InvalidConfig("frame row size overflow".into()))
    }

    pub(super) fn normalized_frame_bytes(self, pixels: u64) -> V4l2Result<usize> {
        let channels = if self == Self::Gray8 { 1 } else { 3 };
        usize::try_from(pixels)
            .ok()
            .and_then(|value| value.checked_mul(channels))
            .ok_or_else(|| V4l2Error::InvalidConfig("normalized frame size overflow".into()))
    }
}

#[cfg(target_os = "linux")]
const fn fourcc(bytes: [u8; 4]) -> u32 {
    u32::from_le_bytes(bytes)
}

#[cfg(target_os = "linux")]
pub(super) fn fourcc_string(value: u32) -> String {
    value
        .to_le_bytes()
        .iter()
        .map(|byte| {
            if byte.is_ascii_graphic() || *byte == b' ' {
                char::from(*byte)
            } else {
                '.'
            }
        })
        .collect()
}
