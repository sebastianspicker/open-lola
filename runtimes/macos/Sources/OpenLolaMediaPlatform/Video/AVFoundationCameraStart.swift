// Starts a camera capture session on a chosen format without letting the session preset replace that format.
#if canImport(AVFoundation)
@preconcurrency import AVFoundation
import CoreMedia

/// Applies `format` and `frameDuration` and starts `session`, holding the device's configuration lock from the
/// first change until `startRunning` returns. Blocks for as long as the camera takes to start.
/// Returns false, with the session stopped, when it did not start.
public func startAVCaptureSession(
    _ session: AVCaptureSession,
    device: AVCaptureDevice,
    format: AVCaptureDevice.Format,
    frameDuration: CMTime?
) throws -> Bool {
    try device.lockForConfiguration()
    defer { device.unlockForConfiguration() }
    device.activeFormat = format
    if let frameDuration {
        device.activeVideoMinFrameDuration = frameDuration
        device.activeVideoMaxFrameDuration = frameDuration
    }
    session.startRunning()
    guard session.isRunning else {
        session.stopRunning()
        return false
    }
    return true
}
#endif
