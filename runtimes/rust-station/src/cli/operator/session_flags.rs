//! Turns `connect`/`listen` flags into the settings and options of a session.

use super::super::route;
use super::OperatorSessionArgs;
use crate::config::{
    default_settings, find_mode, load_settings, CameraMode, StationSettings, VideoBackend,
};
use crate::station::session::load_catalog;
use crate::station::{apply_profile_to_settings, load_session_profile, SessionOptions};

/// Most catalog modes named when the typed values match none.
const LISTED_MODES: usize = 20;

/// The settings and options a `connect`/`listen` run uses, or the exit code and
/// message that refuse it before anything opens.
pub(super) fn prepare_session(
    remote_ip: Option<String>,
    peer_mode: &str,
    args: &OperatorSessionArgs,
) -> Result<(StationSettings, SessionOptions), (i32, String)> {
    let mut settings = load_operator_settings(args.settings.as_deref(), args.session.as_deref())
        .map_err(|error| (1, format!("settings load error: {error}")))?;
    settings = apply_operator_overrides(settings, remote_ip, args);
    apply_control_dialect(&mut settings, args.control_dialect.as_deref())
        .map_err(|error| (2, format!("invalid control dialect: {error}")))?;
    route::apply_route_local_ip(&mut settings, args.local_ip.is_some());
    settings
        .validate()
        .map_err(|error| (2, format!("invalid settings: {error}")))?;
    if !args.timeout.is_finite() || !(0.001..=86400.0).contains(&args.timeout) {
        return Err((
            2,
            "timeout must be finite and between 0.001 and 86400 seconds".into(),
        ));
    }
    let options = select_camera_mode(&mut settings, args)
        .and_then(|()| session_options(args, peer_mode, &settings))
        .map_err(|error| (2, format!("operator options error: {error}")))?;
    Ok((settings, options))
}

pub(in crate::cli) fn apply_control_dialect(
    settings: &mut StationSettings,
    dialect: Option<&str>,
) -> Result<(), String> {
    if let Some(dialect) = dialect {
        settings.network.control_dialect = serde_json::from_value(serde_json::json!(dialect))
            .map_err(|error| error.to_string())?;
    }
    Ok(())
}

pub(super) fn apply_operator_overrides(
    mut settings: StationSettings,
    remote_ip: Option<String>,
    args: &OperatorSessionArgs,
) -> StationSettings {
    apply_network_overrides(&mut settings, remote_ip, args);
    apply_audio_overrides(&mut settings, args);
    apply_video_overrides(&mut settings, args);
    if let Some(directory) = args.record.as_ref() {
        settings.recording.enabled = true;
        settings.recording.path = directory.display().to_string();
    }
    settings
}

fn apply_network_overrides(
    settings: &mut StationSettings,
    remote_ip: Option<String>,
    args: &OperatorSessionArgs,
) {
    if let Some(remote_ip) = remote_ip {
        settings.network.remote_ip = remote_ip;
    }
    if let Some(value) = args.local_ip.as_ref() {
        settings.network.local_ip = value.clone();
    }
    if let Some(value) = args.bind_ip.as_ref() {
        settings.network.bind_ip = value.clone();
    }
    if let Some(value) = args.sid.as_ref() {
        settings.network.session_id = *value;
    }
    if let Some(value) = args.packet_size.as_ref() {
        settings.network.video_packet_size = *value;
    }
}

fn apply_audio_overrides(settings: &mut StationSettings, args: &OperatorSessionArgs) {
    if let Some(backend) = args.audio_backend {
        settings.audio.backend = backend.into();
    }
    if let Some(value) = args.input_device.as_ref() {
        settings.audio.input_device = value.clone();
    }
    if let Some(value) = args.output_device.as_ref() {
        settings.audio.output_device = value.clone();
    }
    if let Some(value) = args.video_device.as_ref() {
        settings.video.device = value.clone();
    }
    if let Some(value) = args.pixel_format.as_ref() {
        settings.video.pixel_format = value.clone();
    }
    if let Some(value) = args.sr.as_ref() {
        settings.audio.sample_rate = *value;
    }
    if let Some(value) = args.bps.as_ref() {
        settings.audio.bits_per_sample = *value;
    }
    if let Some(value) = args.channels.as_ref() {
        settings.audio.channels = *value;
    }
    if let Some(value) = args.audio_frames_per_callback.as_ref() {
        settings.audio.buffer_samples = *value;
    }
}

fn apply_video_overrides(settings: &mut StationSettings, args: &OperatorSessionArgs) {
    if let Some(backend) = args.camera_backend {
        settings.video.backend = backend.into();
    }
    if let Some(value) = args.width.as_ref() {
        settings.video.width = *value;
    }
    if let Some(value) = args.height.as_ref() {
        settings.video.height = *value;
    }
    if let Some(value) = args.fps.as_ref() {
        settings.video.fps = *value;
    }
    if let Some(value) = args.bpp.as_ref() {
        settings.video.bpp = *value;
    }
    if let Some(value) = args.bayer.as_ref() {
        settings.video.bayer = *value;
    }
    if let Some(value) = args.compression {
        settings.video.compression = value == 1;
    }
}

/// A XIMEA session takes its picture from a catalog mode, so typed values choose
/// the mode instead of being overridden by the configured one.
fn select_camera_mode(
    settings: &mut StationSettings,
    args: &OperatorSessionArgs,
) -> Result<(), String> {
    let geometry = args.width.is_some() || args.height.is_some() || args.bpp.is_some();
    let mode_id = args.camera_mode_id.as_ref();
    let named = mode_id.is_some() || profile_names_camera_mode(args.session.as_deref());
    if settings.video.backend != VideoBackend::Ximea {
        return match mode_id {
            Some(_) => Err(format!(
                "--camera-mode-id selects a XIMEA catalog mode; the {} backend takes --width, --height, --fps and --bpp",
                settings.video.backend
            )),
            None => Ok(()),
        };
    }
    if !named && !geometry && args.fps.is_none() {
        return Ok(());
    }
    if let Some(id) = mode_id {
        settings.video.camera_mode_id.clone_from(id);
    }
    let (path, modes) = load_catalog(settings, None).map_err(|error| error.to_string())?;
    let configured = find_mode(&modes, &settings.video.camera_mode_id).ok_or_else(|| {
        format!(
            "camera mode `{}` is not present in {}",
            settings.video.camera_mode_id,
            path.display()
        )
    })?;
    let mode = if geometry {
        matching_mode(&modes, configured, args)?
    } else {
        configured
    };
    if let Some(fps) = args.fps.filter(|fps| *fps > mode.max_fps) {
        return Err(format!(
            "--fps {fps} is above the {} fps maximum of camera mode {}",
            mode.max_fps, mode.mode_id
        ));
    }
    if geometry || named {
        settings.video.camera_mode_id.clone_from(&mode.mode_id);
        settings.video.width = mode.width;
        settings.video.height = mode.height;
        settings.video.bpp = mode.bits_per_pixel();
        settings.video.fps = settings.video.fps.min(mode.max_fps);
    }
    Ok(())
}

/// A profile that names a mode means its picture size too, like the flag.
fn profile_names_camera_mode(path: Option<&std::path::Path>) -> bool {
    path.and_then(|path| load_session_profile(path).ok())
        .and_then(|profile| profile.present)
        .is_some_and(|fields| fields.contains("camera_mode_id"))
}

/// The mode of the configured camera with every typed value and the configured
/// mode's other values. The choice does not depend on the catalog's order.
fn matching_mode<'a>(
    modes: &'a [CameraMode],
    configured: &CameraMode,
    args: &OperatorSessionArgs,
) -> Result<&'a CameraMode, String> {
    let width = args.width.unwrap_or(configured.width);
    let height = args.height.unwrap_or(configured.height);
    let bpp = args.bpp.unwrap_or_else(|| configured.bits_per_pixel());
    let mut same_camera: Vec<&CameraMode> = modes
        .iter()
        .filter(|mode| mode.vendor == configured.vendor && mode.model == configured.model)
        .collect();
    same_camera.sort_by(|a, b| a.mode_id.cmp(&b.mode_id));
    same_camera
        .iter()
        .copied()
        .filter(|mode| {
            mode.width == width
                && mode.height == height
                && mode.bits_per_pixel() == bpp
                && args.fps.is_none_or(|fps| fps <= mode.max_fps)
        })
        .max_by_key(|mode| {
            (
                mode.mode_id == configured.mode_id,
                mode.max_fps,
                std::cmp::Reverse(&mode.mode_id),
            )
        })
        .ok_or_else(|| {
            let listed: Vec<String> = same_camera
                .iter()
                .take(LISTED_MODES)
                .map(|mode| {
                    format!(
                        "{} {}x{} {} bpp {} fps",
                        mode.mode_id,
                        mode.width,
                        mode.height,
                        mode.bits_per_pixel(),
                        mode.max_fps
                    )
                })
                .collect();
            let fps = args.fps.map_or(String::new(), |fps| format!(" {fps} fps"));
            format!(
                "no {} mode has {width}x{height} {bpp} bpp{fps}; choose one with --camera-mode-id: {}",
                configured.model,
                listed.join(", ")
            )
        })
}

pub(super) fn load_operator_settings(
    settings_path: Option<&std::path::Path>,
    session_path: Option<&std::path::Path>,
) -> Result<StationSettings, String> {
    let mut settings = match settings_path {
        Some(path) if path.is_file() => load_settings(path).map_err(|error| error.to_string()),
        Some(path) => Err(format!("settings file does not exist: {}", path.display())),
        None => Ok(default_settings()),
    }?;
    if let Some(path) = session_path {
        let profile = load_session_profile(path).map_err(|error| error.to_string())?;
        apply_profile_to_settings(&mut settings, &profile);
    }
    Ok(settings)
}

pub(super) fn session_options(
    args: &OperatorSessionArgs,
    peer_mode: &str,
    settings: &StationSettings,
) -> Result<SessionOptions, String> {
    validate_stream_flags(args, settings.video.audio_only)?;
    let mut options = base_session_options(args, peer_mode, settings);
    apply_requested_stream_directions(&mut options, args);
    ensure_stream_enabled(&options)?;
    options
        .validate_duration()
        .map_err(|error| error.to_string())?;
    Ok(options)
}

fn validate_stream_flags(args: &OperatorSessionArgs, saved_audio_only: bool) -> Result<(), String> {
    if args.receive_only && (args.tx_audio || args.tx_video) {
        return Err("--receive-only cannot be combined with a transmit stream flag".into());
    }
    if (args.audio_only || saved_audio_only) && (args.tx_video || args.rx_video) {
        let source = if args.audio_only {
            "--audio-only"
        } else {
            "video.audio_only in the settings"
        };
        return Err(format!(
            "{source} cannot be combined with a video stream flag"
        ));
    }
    Ok(())
}

fn base_session_options(
    args: &OperatorSessionArgs,
    peer_mode: &str,
    settings: &StationSettings,
) -> SessionOptions {
    let mut options = SessionOptions::from_settings(settings);
    options.peer_mode = peer_mode.into();
    options.stream_frames = args.frames.unwrap_or(3).max(1);
    options.duration_sec = args.duration;
    options.control_extras = args.extras && !args.no_extras;
    options.audio_only |= args.audio_only;
    options.frame_rate = args.fps;
    options.test_signal_mode = args.test_signal_mode.clone();
    options
}

fn apply_requested_stream_directions(options: &mut SessionOptions, args: &OperatorSessionArgs) {
    if args.receive_only {
        options.stream_tx_audio = false;
        options.stream_tx_video = false;
    }
    if args.tx_audio || args.rx_audio || args.tx_video || args.rx_video {
        options.stream_tx_audio = args.tx_audio;
        options.stream_rx_audio = args.rx_audio;
        options.stream_tx_video = args.tx_video;
        options.stream_rx_video = args.rx_video;
    }
    if options.audio_only {
        options.stream_tx_video = false;
        options.stream_rx_video = false;
    }
}

fn ensure_stream_enabled(options: &SessionOptions) -> Result<(), String> {
    if !options.stream_tx_audio
        && !options.stream_rx_audio
        && !options.stream_tx_video
        && !options.stream_rx_video
    {
        return Err("at least one stream direction must be enabled".into());
    }
    Ok(())
}
