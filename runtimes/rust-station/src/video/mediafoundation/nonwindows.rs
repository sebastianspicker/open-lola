use super::{MfConfig, MfDeviceInfo, MfError, MfOutput, MfRatio, MfResult};
use std::convert::Infallible;

/// No camera can be open here, so no handle exists.
pub struct MfShutdownHandle(Infallible);

impl MfShutdownHandle {
    pub fn shutdown(&self) {
        match self.0 {}
    }
}

pub(super) struct Camera;

impl Camera {
    pub(super) fn open(_config: &MfConfig) -> MfResult<Self> {
        Err(MfError::UnsupportedPlatform)
    }

    pub(super) fn frame_rate(&self) -> Option<MfRatio> {
        None
    }

    pub(super) fn shutdown_handle(&self) -> MfShutdownHandle {
        unreachable!("open always fails off Windows")
    }

    pub(super) fn grab(&mut self, _output: MfOutput) -> MfResult<Vec<u8>> {
        Err(MfError::UnsupportedPlatform)
    }

    pub(super) fn stop(&mut self) -> MfResult<()> {
        Err(MfError::UnsupportedPlatform)
    }
}

pub(super) fn inventory() -> MfResult<Vec<MfDeviceInfo>> {
    Err(MfError::UnsupportedPlatform)
}
