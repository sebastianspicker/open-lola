//! Private typed handlers for the stable rusty-lola command surface.

use super::{
    station::load_station_settings, Cli, CliAudioBackend, CliPeerMode, CliVideoBackend, Commands,
    EmulationArgs,
};
use crate::audio::split_wav;
use crate::config::{
    default_settings, load_settings, MediaTransportKind, StationSettings, VideoBackend,
    DEFAULT_AUDIO_PORT, DEFAULT_CONTROL_PORT, DEFAULT_VIDEO_PORT,
};
use crate::net::check_reachable;
use crate::station::{
    emulation_modes, find_emulation_mode, run_emulation, run_multi_sid, run_reject_session,
    run_session, save_session_profile, SessionOptions, SessionProfile, SessionRuntimeControl,
};
use crate::ui::{run_interactive_ui, StationUIController};
use crate::video::{convert_path, BayerPattern, ConvertMode, JPEG_QUALITY_RANGE};
use crate::IDENTITY;
use crate::VERSION;
use clap::CommandFactory;
use std::path::PathBuf;

use super::interrupt::{self, CancelWatcher};
use super::notices;
use super::operator::run_operator_command;

pub(super) fn run_command(command: Option<Commands>) -> i32 {
    match command {
        Some(Commands::Status {
            peer,
            local_ip,
            sid,
            port,
            timeout,
            control_dialect,
        }) => super::diagnostics::print_result(super::diagnostics::status(
            &peer,
            local_ip.as_deref(),
            sid,
            port,
            timeout,
            control_dialect.as_deref(),
        )),
        Some(Commands::Selftest { duration }) => {
            super::diagnostics::print_result(super::diagnostics::selftest(duration))
        }
        Some(Commands::DecodePcap { input }) => super::diagnostics::print_result(
            crate::tools::capture::decode_capture(&input).and_then(|summary| {
                serde_json::to_value(summary).map_err(|error| error.to_string())
            }),
        ),
        Some(Commands::Devices) => super::diagnostics::print_result(super::diagnostics::devices()),
        None => default_command(),
        Some(Commands::Identity) => identity_command(),
        Some(Commands::CheckRemote {
            host,
            timeout_ms,
            count,
        }) => check_remote_command(host, timeout_ms, count),
        Some(command @ Commands::Station { .. }) => station_command(command),
        Some(Commands::Connect { remote_ip, options }) => {
            run_operator_command(Some(remote_ip), "remote", options)
        }
        Some(Commands::Listen { remote_ip, options }) => {
            run_operator_command(remote_ip, "listen", options)
        }
        Some(Commands::Emulate { args }) => {
            eprintln!("{}", notices::emulation_notice("emulate"));
            emulation_command(args)
        }
        Some(Commands::Tester { args }) => {
            eprintln!("{}", notices::emulation_notice("tester"));
            emulation_command(args)
        }
        Some(command @ Commands::Ui { .. }) => ui_command(command),
        Some(command @ Commands::Convert { .. }) => convert_command(command),
        Some(command @ Commands::Wavsplit { .. }) => wavsplit_command(command),
        Some(command @ Commands::SessionProfile { .. }) => session_profile_command(command),
        Some(command @ Commands::MultiSid { .. }) => multi_sid_command(command),
    }
}

fn default_command() -> i32 {
    println!("{IDENTITY} v{VERSION}");
    println!(
        "default ports control={DEFAULT_CONTROL_PORT} audio={DEFAULT_AUDIO_PORT} video={DEFAULT_VIDEO_PORT}"
    );
    let commands: Vec<String> = Cli::command()
        .get_subcommands()
        .filter(|command| !command.is_hide_set())
        .map(|command| command.get_name().to_string())
        .collect();
    println!("commands: {}", commands.join(" | "));
    0
}

fn identity_command() -> i32 {
    println!("{IDENTITY} v{VERSION}");
    0
}

fn check_remote_command(host: String, timeout_ms: u32, count: u32) -> i32 {
    let report = check_reachable(&host, timeout_ms, count);
    println!(
        "{}",
        serde_json::to_string_pretty(&report.to_json()).unwrap()
    );
    i32::from(!report.ok)
}

fn station_command(command: Commands) -> i32 {
    let Commands::Station {
        timeout,
        compress,
        no_extras,
        reject,
        frames,
        record,
        preview,
        settings,
        session,
        pcap,
        camera_backend,
        audio_backend,
        peer_mode,
        duration,
        interleaved,
        preview_all,
        pcap_raw,
        pcap_device,
        precheck_reachable,
        reachable_timeout_ms,
        catalog,
        camera_mode_id,
    } = command
    else {
        unreachable!("station handler receives only the station command");
    };
    let mut settings = match load_station_settings(settings.as_deref(), session.as_deref()) {
        Ok(settings) => settings,
        Err(error) => {
            eprintln!("station configuration error: {error}");
            return 1;
        }
    };
    let catalog_flags = catalog.is_some() || camera_mode_id.is_some();
    if let Some(notice) = notices::station_demo_notice(peer_mode) {
        eprintln!("{notice}");
    }
    apply_station_overrides(
        &mut settings,
        camera_mode_id,
        camera_backend,
        audio_backend,
        compress,
        record.as_ref(),
    );
    if let Some(notice) =
        notices::synthetic_media_notice("station", settings.audio.backend, settings.video.backend)
    {
        eprintln!("{notice}");
    }
    let result = if reject {
        run_reject_session(settings, timeout)
    } else {
        run_station_session(
            settings,
            timeout,
            frames,
            no_extras,
            preview,
            peer_mode,
            duration,
            interleaved,
            preview_all,
            pcap || pcap_raw,
            pcap_device,
            precheck_reachable,
            reachable_timeout_ms,
            catalog,
            catalog_flags,
        )
    };
    super::report::finish_run("station", result, None)
}

fn apply_station_overrides(
    settings: &mut StationSettings,
    camera_mode_id: Option<String>,
    camera_backend: Option<CliVideoBackend>,
    audio_backend: Option<CliAudioBackend>,
    compress: bool,
    record: Option<&PathBuf>,
) {
    if let Some(mode) = camera_mode_id {
        settings.video.camera_mode_id = mode;
    }
    if let Some(backend) = camera_backend {
        settings.video.backend = backend.into();
    }
    if let Some(backend) = audio_backend {
        settings.audio.backend = backend.into();
    }
    if compress {
        settings.video.compression = true;
    }
    if let Some(directory) = record {
        settings.recording.enabled = true;
        settings.recording.path = directory.display().to_string();
    }
}

#[allow(clippy::too_many_arguments)]
fn run_station_session(
    settings: StationSettings,
    timeout: f64,
    frames: Option<u32>,
    no_extras: bool,
    preview: Option<PathBuf>,
    peer_mode: CliPeerMode,
    duration: Option<f64>,
    interleaved: bool,
    preview_all: bool,
    use_pcap: bool,
    pcap_device: Option<String>,
    precheck_reachable: bool,
    reachable_timeout_ms: Option<u32>,
    catalog: Option<PathBuf>,
    catalog_flags: bool,
) -> crate::station::SessionResult {
    let mut options = SessionOptions::from_settings(&settings);
    // The station demo keeps its small stream cap; LAN sessions use connect/listen.
    let demo = SessionOptions::demo();
    options.max_stream_width = demo.max_stream_width;
    options.max_stream_height = demo.max_stream_height;
    options.stream_frames = frames.unwrap_or(3).max(1);
    // Only the diagnostic peer on this host is asked for extras.
    options.control_extras = !no_extras && matches!(peer_mode, CliPeerMode::Loopback);
    options.preview_dir = preview;
    options.preview_all_frames = preview_all;
    options.peer_mode = peer_mode.as_str().into();
    options.duration_sec = duration;
    options.interleaved_av = interleaved;
    if use_pcap {
        options.media_transport = Some(MediaTransportKind::Npcap);
    } else if matches!(peer_mode, CliPeerMode::Loopback) {
        // A saved Npcap choice is for the LAN; the raw plane cannot reach this host.
        options.media_transport = Some(MediaTransportKind::Udp);
    }
    if pcap_device.is_some() {
        options.pcap_device = pcap_device;
    }
    if precheck_reachable {
        options.precheck_reachable = Some(true);
    }
    if reachable_timeout_ms.is_some() {
        options.reachability_timeout_ms = reachable_timeout_ms;
    }
    // A catalog or mode named on the command line applies with any camera backend.
    options.use_catalog_geometry |= catalog_flags;
    if catalog.is_some() {
        options.catalog_path = catalog;
    }
    interrupt::install();
    let control = SessionRuntimeControl::default();
    options.runtime_control = Some(control.clone());
    let _watcher = CancelWatcher::spawn(control, interrupt::interrupted);
    run_session(settings, timeout, options)
}

fn emulation_command(args: EmulationArgs) -> i32 {
    let EmulationArgs {
        mode,
        frames,
        timeout,
        compress,
        list_modes,
    } = args;
    if list_modes {
        for mode in emulation_modes() {
            println!(
                "{} {}x{} {} — {}",
                mode.mode_id, mode.width, mode.height, mode.pixel_format, mode.description
            );
        }
        return 0;
    }
    match run_emulation(mode.as_deref(), timeout, frames, compress) {
        Ok(report) => {
            println!(
                "{}",
                serde_json::to_string_pretty(&report.to_json()).unwrap()
            );
            i32::from(!report.ok)
        }
        Err(error) => {
            eprintln!("{error}");
            i32::from(find_emulation_mode(mode.as_deref()).is_err()) + 1
        }
    }
}

fn ui_command(command: Commands) -> i32 {
    let Commands::Ui {
        headless,
        run_check,
        run_connect,
        timeout,
        frames,
        allow_multiple,
        settings: settings_path,
        camera_backend,
        audio_backend,
    } = command
    else {
        unreachable!("UI handler receives only the UI command");
    };
    if allow_multiple {
        eprintln!("--allow-multiple is not supported: the UI has no multi-instance mode");
        return 2;
    }
    let settings = match ui_settings(settings_path.as_deref(), camera_backend, audio_backend) {
        Ok(settings) => settings,
        Err(error) => {
            eprintln!("ui configuration error: {error}");
            return 1;
        }
    };
    if headless || run_check || run_connect {
        return headless_ui_command(
            settings,
            run_check,
            run_connect,
            timeout.unwrap_or(5.0),
            frames.unwrap_or(3),
        );
    }
    if timeout.is_some() || frames.is_some() {
        eprintln!("--timeout and --frames need --headless, --run-check or --run-connect");
        return 2;
    }
    interrupt::install();
    match run_interactive_ui(settings, settings_path, interrupt::interrupted) {
        Ok(()) => 0,
        Err(error) => {
            eprintln!("{error}");
            1
        }
    }
}

/// The settings the UI starts with: the file or the defaults, then the backends
/// named by flags.
fn ui_settings(
    path: Option<&std::path::Path>,
    camera_backend: Option<CliVideoBackend>,
    audio_backend: Option<CliAudioBackend>,
) -> Result<StationSettings, String> {
    let mut settings = match path {
        Some(path) if path.is_file() => load_settings(path).map_err(|error| error.to_string())?,
        Some(path) => return Err(format!("settings file does not exist: {}", path.display())),
        None => default_settings(),
    };
    if let Some(backend) = camera_backend {
        settings.video.backend = backend.into();
    }
    // A saved picture size is kept.
    if path.is_none() && settings.video.backend == VideoBackend::Diagnostic {
        settings.video.width = 160;
        settings.video.height = 120;
        settings.video.camera_mode_id = "diagnostic-160x120".into();
    }
    if let Some(backend) = audio_backend {
        settings.audio.backend = backend.into();
    }
    Ok(settings)
}

fn headless_ui_command(
    settings: StationSettings,
    run_check: bool,
    run_connect: bool,
    timeout: f64,
    frames: u32,
) -> i32 {
    let mut controller = StationUIController::new(Some(settings));
    let report = controller.run_headless(run_check, run_connect, timeout, frames);
    println!("{}", serde_json::to_string_pretty(&report).unwrap());
    i32::from(
        !report
            .get("ok")
            .and_then(|value| value.as_bool())
            .unwrap_or(false),
    )
}

fn convert_command(command: Commands) -> i32 {
    let Commands::Convert {
        mode,
        input,
        output,
        pattern,
        bayer,
        quality,
        jpeg_quality,
        overwrite,
    } = command
    else {
        unreachable!("convert handler receives only the convert command");
    };
    let Some(mode) = ConvertMode::parse(&mode) else {
        eprintln!("unknown mode {mode}; use debayer|bgr2rgb|bmp2jpeg");
        return 2;
    };
    let pattern = bayer.unwrap_or(pattern);
    let Some(pattern) = BayerPattern::parse(&pattern) else {
        eprintln!("unknown bayer pattern {pattern}; use BGGR|GBRG|RGGB|GRBG");
        return 2;
    };
    let quality = jpeg_quality.unwrap_or(quality);
    if !JPEG_QUALITY_RANGE.contains(&quality) {
        eprintln!("JPEG quality {quality} must be {JPEG_QUALITY_RANGE:?}");
        return 2;
    }
    match convert_path(&input, &output, mode, pattern, quality, overwrite) {
        Ok(paths) => {
            for path in paths {
                println!("{}", path.display());
            }
            0
        }
        Err(error) => {
            eprintln!("convert error: {error}");
            1
        }
    }
}

fn wavsplit_command(command: Commands) -> i32 {
    let Commands::Wavsplit {
        in_file,
        src,
        out,
        out_dir,
        overwrite,
    } = command
    else {
        unreachable!("wavsplit handler receives only the wavsplit command");
    };
    let Some(source) = in_file.or(src) else {
        eprintln!("wavsplit requires --in or positional src");
        return 2;
    };
    match split_wav(&source, out_dir.or(out).as_deref(), overwrite) {
        Ok(paths) => {
            for path in paths {
                println!("{}", path.display());
            }
            0
        }
        Err(error) => {
            eprintln!("wavsplit error: {error}");
            1
        }
    }
}

fn session_profile_command(command: Commands) -> i32 {
    let Commands::SessionProfile {
        out,
        remote,
        camera_mode_id,
        sid,
    } = command
    else {
        unreachable!("session-profile handler receives only the session-profile command");
    };
    let profile = SessionProfile {
        remote_ip: remote,
        camera_mode_id,
        session_id: sid,
        ..SessionProfile::default()
    };
    match save_session_profile(&out, &profile) {
        Ok(path) => {
            println!("{}", path.display());
            0
        }
        Err(error) => {
            eprintln!("session-profile error: {error}");
            1
        }
    }
}

fn multi_sid_command(command: Commands) -> i32 {
    let Commands::MultiSid {
        sids,
        timeout,
        frames,
        concurrent,
        remote,
    } = command
    else {
        unreachable!("multi-sid handler receives only the multi-sid command");
    };
    let ids = match parse_session_ids(&sids) {
        Some(ids) => ids,
        None => {
            eprintln!("invalid --sids {sids}");
            return 2;
        }
    };
    match run_multi_sid(&ids, &remote, timeout, frames, concurrent) {
        Ok(report) => {
            println!(
                "{}",
                serde_json::to_string_pretty(&report.to_json()).unwrap()
            );
            i32::from(!report.ok)
        }
        Err(error) => {
            eprintln!("multi-sid error: {error}");
            1
        }
    }
}

fn parse_session_ids(value: &str) -> Option<Vec<i64>> {
    value
        .split(',')
        .map(|part| part.trim().parse::<i64>())
        .collect::<Result<Vec<_>, _>>()
        .ok()
        .filter(|ids| !ids.is_empty())
        .filter(|ids| ids.iter().all(|id| u32::try_from(*id).is_ok()))
}
