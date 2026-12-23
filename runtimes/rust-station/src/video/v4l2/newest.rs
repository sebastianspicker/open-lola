//! Picks the newest of the buffers a capture driver has ready.

use super::V4l2Result;

/// Starting from the first ready buffer, takes up to `limit` in all and returns
/// the newest. Every older one goes back to the driver, also when a step fails.
#[doc(hidden)]
pub fn dequeue_newest<B>(
    first: B,
    limit: usize,
    mut next_ready: impl FnMut() -> V4l2Result<Option<B>>,
    mut give_back: impl FnMut(B) -> V4l2Result<()>,
) -> V4l2Result<B> {
    let mut newest = first;
    for _ in 1..limit {
        match next_ready() {
            Ok(Some(buffer)) => {
                if let Err(error) = give_back(std::mem::replace(&mut newest, buffer)) {
                    let _ = give_back(newest);
                    return Err(error);
                }
            }
            Ok(None) => break,
            Err(error) => {
                let _ = give_back(newest);
                return Err(error);
            }
        }
    }
    Ok(newest)
}
