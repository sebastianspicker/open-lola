//! Strict xiAPI camera backend, probe, and shipping helpers.

mod diagnostic;
mod ffi;
mod frame;
mod strict;
#[cfg(test)]
mod tests;
mod types;

pub use diagnostic::{probe_ximea, CameraBackendInfo};
pub use ffi::{load_xiapi, XiApiLibrary};
pub use frame::{grab_error, image_len, pack_image, XimeaImageInfo};
#[doc(hidden)]
pub use strict::request_newest_frame;
pub use strict::{apply_configuration, open_ximea_strict, StrictXimeaCamera};
pub use types::{
    XimeaColorMode, XimeaConfig, XimeaError, XimeaFrame, XimeaPixelFormat, XimeaResult,
};
