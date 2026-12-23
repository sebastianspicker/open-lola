//! Turns one captured camera image into the picture the session shows, sends and records.

use super::SessionOptions;
use crate::config::ColorSettings;
use crate::station::av_productivity::{centered_crop_or_scale, scale_mosaic};
use crate::video::{apply_colors, demosaic_mono8, resize_nn, BayerPattern};

#[doc(hidden)]
#[derive(Debug)]
pub struct Picture {
    pub pixels: Vec<u8>,
    pub format: String,
    pub bayer_applied: bool,
    pub color_applied: bool,
}

/// Demosaics at capture size, then scales, then applies the colour gains. `bayer` is the
/// sensor pattern of a raw camera, `None` for any other camera.
#[doc(hidden)]
pub fn prepare_picture(
    raw: Vec<u8>,
    pix_fmt: String,
    (full_w, full_h): (u32, u32),
    (stream_w, stream_h): (u32, u32),
    options: &SessionOptions,
    bayer: Option<BayerPattern>,
    colors: Option<&ColorSettings>,
) -> Picture {
    let demosaiced = bayer
        .filter(|_| options.auto_bayer && pix_fmt == "Mono8")
        .and_then(|pattern| demosaic_mono8(&raw, full_w, full_h, pattern).ok());
    let bayer_applied = demosaiced.is_some();
    let (mut pixels, format) = match demosaiced {
        Some(rgb) => (rgb, "RGB24".to_string()),
        None => (raw, pix_fmt),
    };
    // A raw camera's picture that was not demosaiced is still a mosaic.
    let mosaic = bayer.is_some() && !bayer_applied && format == "Mono8";
    if stream_w != full_w || stream_h != full_h {
        let bpp = if format == "RGB24" { 3 } else { 1 };
        let resize = || resize_nn(&pixels, full_w, full_h, stream_w, stream_h, bpp);
        let cells = mosaic
            .then(|| {
                scale_mosaic(
                    &pixels,
                    (full_w, full_h),
                    (stream_w, stream_h),
                    options.use_centered_scale,
                )
            })
            .flatten();
        pixels = if let Some(cells) = cells {
            cells
        } else if options.use_centered_scale {
            centered_crop_or_scale(&pixels, full_w, full_h, stream_w, stream_h, &format)
                .unwrap_or_else(|_| resize())
        } else {
            resize()
        };
    }
    let mut color_applied = false;
    if let Some(colors) = colors {
        if let Ok(out) = apply_colors(&pixels, stream_w, stream_h, &format, colors) {
            pixels = out;
            color_applied = true;
        }
    }
    Picture {
        pixels,
        format,
        bayer_applied,
        color_applied,
    }
}
