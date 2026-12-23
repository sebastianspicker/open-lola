use super::ffi::{load_xiapi, xi_lock, XiApiLibrary};
use super::frame::check_geometry;
use super::types::*;

pub(super) struct XiHandle {
    pub(super) lib: XiApiLibrary,
    pub(super) handle: *mut std::ffi::c_void,
    pub(super) acquiring: bool,
}

impl Drop for XiHandle {
    fn drop(&mut self) {
        if self.acquiring {
            self.lib.stop_acquisition(self.handle);
        }
        self.lib.close_device(self.handle);
    }
}

impl XiHandle {
    pub(super) fn start_checked(&mut self) -> XimeaResult<()> {
        if self.acquiring {
            return Ok(());
        }
        self.lib
            .start_acquisition(self.handle)
            .map_err(|detail| XimeaError::Native {
                operation: "xiStartAcquisition",
                detail,
            })?;
        self.acquiring = true;
        Ok(())
    }

    pub(super) fn stop_checked(&mut self) -> XimeaResult<()> {
        if !self.acquiring {
            return Ok(());
        }
        self.lib.stop_acquisition_checked(self.handle)?;
        self.acquiring = false;
        Ok(())
    }
}

const CONFIGURATION_ORDER: [&str; 8] = [
    "offsetX",
    "offsetY",
    "width",
    "height",
    "imgdataformat",
    "acq_timing_mode",
    "framerate",
    "exposure",
];

/// Applies the full, geometry-first xiAPI configuration before acquisition.
///
/// Kept independent of a loaded library so the order and failure behaviour can
/// be tested deterministically without a camera or vendor DLL.
#[doc(hidden)]
pub fn apply_configuration(
    config: &XimeaConfig,
    mut set_parameter: impl FnMut(&'static str, i32) -> XimeaResult<()>,
) -> XimeaResult<()> {
    let values = [
        config.roi_offset_x,
        config.roi_offset_y,
        config.width,
        config.height,
        config.pixel_format_code() as u32,
        XI_ACQ_TIMING_MODE_FRAME_RATE as u32,
        config.frame_rate,
        config.exposure_us,
    ];
    let mut free_run = false;
    for (name, value) in CONFIGURATION_ORDER.into_iter().zip(values) {
        match name {
            "acq_timing_mode" => {
                free_run = select_timing_mode(&mut set_parameter)? == XI_ACQ_TIMING_MODE_FREE_RUN;
            }
            // A free-running camera has no frame rate to set.
            "framerate" if free_run => {}
            _ => set_parameter(name, value as i32)?,
        }
    }
    Ok(())
}

/// Camera families support different timing modes, so a refused one falls back.
fn select_timing_mode(
    set_parameter: &mut impl FnMut(&'static str, i32) -> XimeaResult<()>,
) -> XimeaResult<i32> {
    let Err(refused) = set_parameter("acq_timing_mode", XI_ACQ_TIMING_MODE_FRAME_RATE) else {
        return Ok(XI_ACQ_TIMING_MODE_FRAME_RATE);
    };
    for (mode, label) in [
        (XI_ACQ_TIMING_MODE_FRAME_RATE_LIMIT, "a frame-rate limit"),
        (XI_ACQ_TIMING_MODE_FREE_RUN, "free run"),
    ] {
        if set_parameter("acq_timing_mode", mode).is_ok() {
            eprintln!(
                "warning: XIMEA camera refused the frame-rate timing mode ({refused}); using {label}"
            );
            return Ok(mode);
        }
    }
    Err(refused)
}

/// Asks xiGetImage for the newest frame instead of the oldest queued one. A camera
/// that refuses still captures, with the driver queue in front.
#[doc(hidden)]
pub fn request_newest_frame(set_parameter: impl FnOnce(&'static str, i32) -> XimeaResult<()>) {
    if let Err(refused) = set_parameter("recent_frame", 1) {
        eprintln!("warning: XIMEA camera refused `recent_frame` ({refused}); video may lag behind");
    }
}

fn validate_frame(
    config: &XimeaConfig,
    pixels: &[u8],
    width: u32,
    height: u32,
    pixel_format: &str,
) -> XimeaResult<()> {
    check_geometry(config, width, height, pixel_format)?;
    let expected_len = (width as usize)
        .checked_mul(height as usize)
        .and_then(|pixels| pixels.checked_mul(config.pixel_format.bytes_per_pixel()))
        .ok_or_else(|| {
            XimeaError::InvalidFrame(format!(
                "returned dimensions {width}x{height} overflow the expected payload size"
            ))
        })?;
    if pixels.len() != expected_len {
        return Err(XimeaError::InvalidFrame(format!(
            "returned {} bytes; expected {expected_len} for {width}x{height} {pixel_format}",
            pixels.len()
        )));
    }
    Ok(())
}

/// Strict xiAPI camera session. Native failures are terminal to the caller and
/// never replaced by synthetic frames.
pub struct StrictXimeaCamera {
    xi: XiHandle,
    config: XimeaConfig,
}

impl StrictXimeaCamera {
    pub fn open(config: XimeaConfig) -> XimeaResult<Self> {
        config.validate()?;
        let _guard = xi_lock().lock().unwrap_or_else(|e| e.into_inner());
        let lib = load_xiapi().map_err(|detail| XimeaError::Native {
            operation: "xiAPI load",
            detail,
        })?;
        let count = lib
            .get_number_devices()
            .map_err(|detail| XimeaError::Native {
                operation: "xiGetNumberDevices",
                detail,
            })?;
        if config.camera_index >= count {
            return Err(XimeaError::Native {
                operation: "xiOpenDevice",
                detail: format!(
                    "camera index {} out of range for {count} discovered device(s)",
                    config.camera_index
                ),
            });
        }
        let handle = lib
            .open_device(config.camera_index)
            .map_err(|detail| XimeaError::Native {
                operation: "xiOpenDevice",
                detail,
            })?;
        let xi = XiHandle {
            lib,
            handle,
            acquiring: false,
        };
        // Every setting is mandatory in the strict path. A failed setting
        // immediately drops this sole-owner handle and can never yield a
        // diagnostic or synthetic frame.
        apply_configuration(&config, |name, value| {
            xi.lib.set_param_int_checked(xi.handle, name, value)
        })?;
        request_newest_frame(|name, value| xi.lib.set_param_int_checked(xi.handle, name, value));
        Ok(Self { xi, config })
    }

    pub fn start(&mut self) -> XimeaResult<()> {
        let _guard = xi_lock().lock().unwrap_or_else(|e| e.into_inner());
        self.xi.start_checked()
    }

    pub fn grab(&mut self) -> XimeaResult<XimeaFrame> {
        if !self.xi.acquiring {
            return Err(XimeaError::NotStarted);
        }
        let _guard = xi_lock().lock().unwrap_or_else(|e| e.into_inner());
        let frame = self.xi.lib.get_image(self.xi.handle, &self.config)?;
        validate_frame(
            &self.config,
            &frame.pixels,
            frame.width,
            frame.height,
            &frame.pixel_format,
        )?;
        Ok(frame)
    }

    pub fn stop(&mut self) -> XimeaResult<()> {
        let _guard = xi_lock().lock().unwrap_or_else(|e| e.into_inner());
        self.xi.stop_checked()
    }
}

/// Open the strict native path. This is the session-integration entry point.
pub fn open_ximea_strict(config: XimeaConfig) -> XimeaResult<StrictXimeaCamera> {
    StrictXimeaCamera::open(config)
}

#[cfg(test)]
#[path = "strict_tests.rs"]
mod tests;
