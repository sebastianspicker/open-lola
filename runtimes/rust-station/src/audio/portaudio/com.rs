//! COM for the thread that opens a PortAudio stream. The ASIO host API creates
//! its driver object on that thread but initialises COM only on the thread that
//! initialised PortAudio.

#[cfg(windows)]
mod native {
    use std::ffi::c_void;
    use std::marker::PhantomData;

    const COINIT_APARTMENTTHREADED: u32 = 0x2;
    /// The thread already has COM in another mode.
    const RPC_E_CHANGED_MODE: i32 = 0x8001_0106_u32 as i32;

    #[link(name = "ole32")]
    extern "system" {
        fn CoInitializeEx(reserved: *const c_void, mode: u32) -> i32;
        fn CoUninitialize();
    }

    /// One `CoInitializeEx` of this thread, balanced on drop. The raw pointer
    /// marker keeps the value on the thread that made it.
    pub(in super::super) struct StreamThreadCom {
        uninitialize: bool,
        _this_thread: PhantomData<*const ()>,
    }

    impl StreamThreadCom {
        pub(in super::super) fn enter() -> Result<Self, String> {
            // SAFETY: the reserved pointer is null and the mode is a COINIT value.
            let result = unsafe { CoInitializeEx(std::ptr::null(), COINIT_APARTMENTTHREADED) };
            if result < 0 && result != RPC_E_CHANGED_MODE {
                return Err(format!("CoInitializeEx failed: HRESULT 0x{result:08X}"));
            }
            Ok(Self {
                // S_OK and S_FALSE both need a matching CoUninitialize.
                uninitialize: result >= 0,
                _this_thread: PhantomData,
            })
        }
    }

    impl Drop for StreamThreadCom {
        fn drop(&mut self) {
            if self.uninitialize {
                // SAFETY: balances the successful CoInitializeEx of `enter`; the
                // type is not `Send`, so this is the same thread.
                unsafe { CoUninitialize() };
            }
        }
    }
}

#[cfg(windows)]
pub(super) use native::StreamThreadCom;

/// Only Windows has COM.
#[cfg(not(windows))]
pub(super) struct StreamThreadCom;

#[cfg(not(windows))]
impl StreamThreadCom {
    pub(super) fn enter() -> Result<Self, String> {
        Ok(Self)
    }
}
