//! Turns what xiGetImage reports into a tightly packed Mono8 or RGB24 frame.

use super::types::*;
use crate::video::convert::swap_red_blue;

/// The `XI_IMG` fields that decide how much of the vendor buffer may be read.
#[doc(hidden)]
#[derive(Debug, Clone, Copy)]
pub struct XimeaImageInfo {
    pub width: u32,
    pub height: u32,
    pub format: i32,
    pub padding_x: u32,
    /// Zero unless the SDK filled it, which it only promises under the safe buffer policy.
    pub bp_size: u32,
}

/// The error for a failed xiGetImage return code.
#[doc(hidden)]
pub fn grab_error(code: i32) -> XimeaError {
    match code {
        XI_NO_IMAGE | XI_TIMEOUT => XimeaError::Timeout(code),
        _ => XimeaError::Native {
            operation: "xiGetImage",
            detail: code.to_string(),
        },
    }
}

/// Rejects a frame whose size or format differs from the configuration.
pub(super) fn check_geometry(
    config: &XimeaConfig,
    width: u32,
    height: u32,
    pixel_format: &str,
) -> XimeaResult<()> {
    let expected_format = config.pixel_format.name();
    if width != config.width || height != config.height {
        return Err(XimeaError::InvalidFrame(format!(
            "returned {width}x{height}, configured {}x{}",
            config.width, config.height
        )));
    }
    if pixel_format != expected_format {
        return Err(XimeaError::InvalidFrame(format!(
            "returned {pixel_format}, configured {expected_format}"
        )));
    }
    Ok(())
}

/// Bytes from the first to the last pixel in the vendor buffer. Padding after the last line
/// is left out, because the buffer may end there.
#[doc(hidden)]
pub fn image_len(config: &XimeaConfig, info: &XimeaImageInfo) -> XimeaResult<usize> {
    let format = match info.format {
        XI_MONO8 => "Mono8".to_string(),
        XI_RGB24 => "RGB24".to_string(),
        code => format!("xiAPI({code})"),
    };
    check_geometry(config, info.width, info.height, &format)?;
    let len = (info.width as usize)
        .checked_mul(config.pixel_format.bytes_per_pixel())
        .and_then(|row| {
            let stride = row.checked_add(info.padding_x as usize)?;
            let before_last = (info.height as usize).checked_sub(1)?;
            stride.checked_mul(before_last)?.checked_add(row)
        })
        .filter(|len| isize::try_from(*len).is_ok())
        .ok_or_else(|| {
            XimeaError::InvalidFrame(format!(
                "returned {}x{} with {} padding bytes, which overflows the buffer size",
                info.width, info.height, info.padding_x
            ))
        })?;
    if info.bp_size != 0 && len > info.bp_size as usize {
        return Err(XimeaError::InvalidFrame(format!(
            "returned {} bytes; expected {len}",
            info.bp_size
        )));
    }
    Ok(len)
}

/// Copies the image row by row without its padding. xiAPI's RGB24 is blue-green-red in
/// memory, so it is reordered to the station's RGB24.
#[doc(hidden)]
pub fn pack_image(config: &XimeaConfig, buffer: &[u8], padding_x: u32) -> Vec<u8> {
    let row = config.width as usize * config.pixel_format.bytes_per_pixel();
    let mut pixels = Vec::with_capacity(row * config.height as usize);
    for line in buffer.chunks(row + padding_x as usize) {
        pixels.extend_from_slice(&line[..row]);
    }
    if config.pixel_format == XimeaPixelFormat::Rgb24 {
        swap_red_blue(&mut pixels);
    }
    pixels
}
