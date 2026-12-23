//! Buffer counts and device node order, kept apart from the Linux calls.

use std::path::PathBuf;

const MINIMUM_BUFFER_COUNT: u32 = 2;
/// `VIDEO_MAX_FRAME` of `videodev2.h`; a driver may allocate more buffers than
/// were requested.
const MAXIMUM_BUFFER_COUNT: u32 = 32;

#[doc(hidden)]
pub fn usable_buffer_count(count: u32) -> bool {
    (MINIMUM_BUFFER_COUNT..=MAXIMUM_BUFFER_COUNT).contains(&count)
}

/// Orders `/dev/videoN` paths by N, so that 2 comes before 10.
#[doc(hidden)]
pub fn sort_video_nodes(paths: &mut [PathBuf]) {
    paths.sort_by_cached_key(|path| {
        let number = path
            .file_name()
            .and_then(|name| name.to_str())
            .and_then(|name| name.strip_prefix("video"))
            .and_then(|suffix| suffix.parse::<u32>().ok());
        (number, path.clone())
    });
}
