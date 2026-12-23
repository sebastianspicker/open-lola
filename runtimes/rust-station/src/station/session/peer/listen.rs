use super::super::audio_receive::AudioReceiveQueue;
use super::super::backends::SessionAudioBackend;
use super::super::capture::CaptureWorker;
use super::super::colors::{load_shipped_colors, session_color_settings};
use super::super::control::QuickconnAckCache;
use super::super::lifecycle::record_transport_monitor;
use super::super::media::SessionMediaTransport;
use super::super::stream::run_interleaved_stream;
use super::super::stream_start::record_stream_start;
use super::super::video::VideoReceiveQueue;
use super::super::{SessionOptions, SessionResult};
use super::cleanup::ListenerControlCleanup;
use crate::config::StationSettings;
use crate::net::Udp;
use crate::protocol::FrameReassembler;
use crate::station::monitor::NetworkMonitor;
use crate::station::recording_worker::SessionRecorder as DualStreamRecorder;
use crate::station::sync::lock_unpoison;
use crate::station::SessionError;
use crate::video::BayerPattern;
use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::Instant;

#[allow(clippy::too_many_arguments)]
pub(super) fn run_listen_media(
    settings: &StationSettings,
    options: &SessionOptions,
    shared: &Arc<Mutex<SessionResult>>,
    control_socket: &Udp,
    control_peer: SocketAddr,
    peer_audio_port: u16,
    peer_video_port: u16,
    packet_size: usize,
    n_frames: u32,
    negotiated: &crate::protocol::MediaSettings,
    transport: &mut SessionMediaTransport,
    quickconn_ack: Option<&QuickconnAckCache>,
    control_cleanup: &mut ListenerControlCleanup<'_>,
) -> Result<(), SessionError> {
    let video_compressed = negotiated.compression == 1;
    let remote_video_bpp = negotiated.bits_per_pixel;
    let do_audio = options.stream_tx_audio || options.stream_rx_audio;
    let peer_audio = SocketAddr::new(control_peer.ip(), peer_audio_port);
    let peer_video = SocketAddr::new(control_peer.ip(), peer_video_port);
    let mut audio = match do_audio
        .then(|| SessionAudioBackend::open(settings, options))
        .transpose()
    {
        Ok(audio) => audio,
        Err(error) => {
            control_cleanup.finalize();
            return Err(error);
        }
    };
    let started = Instant::now();
    let bayer_pattern = BayerPattern::parse(&options.bayer_pattern).unwrap_or(BayerPattern::Bggr);
    let (stream_w, stream_h) = (negotiated.width, negotiated.height);
    let mut capture = if options.stream_tx_video && !options.audio_only {
        let mode = super::super::backends::SessionCameraBackend::synthetic_mode(
            settings,
            settings.video.camera_mode_id.clone(),
        );
        match CaptureWorker::start(
            settings,
            options,
            mode,
            packet_size,
            stream_w,
            stream_h,
            session_color_settings(options, load_shipped_colors),
            bayer_pattern,
            video_compressed,
        ) {
            Ok(worker) => Some(worker),
            Err(error) => {
                control_cleanup.finalize();
                if let Some(audio) = audio.as_mut() {
                    let _ = audio.stop();
                }
                return Err(error);
            }
        }
    } else {
        None
    };
    record_backend_selection(shared, &audio, &capture, video_compressed, n_frames);
    if let Some(Err(error)) = audio
        .as_mut()
        .map(SessionAudioBackend::start_with_empty_capture)
    {
        control_cleanup.finalize();
        return Err(error);
    }
    let mut recorder = DualStreamRecorder::for_session(settings, options);
    let mut monitor = NetworkMonitor::new();
    record_stream_start(
        &mut lock_unpoison(shared),
        &mut monitor,
        settings,
        options,
        matches!(transport, SessionMediaTransport::Npcap(_)),
    );
    // The peer's video arrives at the rate it asked for.
    monitor.remote_fps_settings = f64::from(negotiated.fps);
    let mut v_re = FrameReassembler::strict_video();
    let mut audio_queue = AudioReceiveQueue::new(settings);
    let mut video_queue = VideoReceiveQueue::new(
        settings.network.video_receive_queue_depth,
        settings.network.video_receive_prefill,
    );
    if video_compressed {
        video_queue = video_queue.with_decoder(stream_w, stream_h, remote_video_bpp);
    }
    let primary = {
        let mut result = lock_unpoison(shared);
        run_interleaved_stream(
            capture.as_mut(),
            audio.as_mut(),
            transport,
            settings,
            options,
            &mut result,
            n_frames,
            started,
            peer_audio,
            peer_video,
            control_socket,
            control_peer,
            video_compressed,
            remote_video_bpp,
            stream_w,
            stream_h,
            &mut recorder,
            &mut monitor,
            &mut audio_queue,
            &mut v_re,
            &mut video_queue,
            quickconn_ack,
        )
    };
    // The responder uses the observed control source, not configured remote
    // address/port. These datagrams must leave while all sockets are live.
    control_cleanup.finalize();
    finalize_listen_resources(
        shared,
        transport,
        &mut monitor,
        &mut recorder,
        audio,
        capture,
    );
    primary
}

fn record_backend_selection(
    shared: &Arc<Mutex<SessionResult>>,
    audio: &Option<SessionAudioBackend>,
    capture: &Option<CaptureWorker>,
    video_compressed: bool,
    n_frames: u32,
) {
    let mut result = lock_unpoison(shared);
    result.audio_backend = audio.as_ref().map_or("", SessionAudioBackend::name).into();
    result.camera_backend = capture.as_ref().map_or("", CaptureWorker::name).into();
    result.camera_frame_rate = capture.as_ref().and_then(CaptureWorker::frame_rate);
    result.compression_used = video_compressed;
    result.stream_frames = n_frames;
}

fn finalize_listen_resources(
    shared: &Arc<Mutex<SessionResult>>,
    transport: &mut SessionMediaTransport,
    monitor: &mut NetworkMonitor,
    recorder: &mut Option<DualStreamRecorder>,
    audio: Option<SessionAudioBackend>,
    capture: Option<CaptureWorker>,
) {
    let mut errors = Vec::new();
    let mut result = lock_unpoison(shared);
    if let Err(error) = record_transport_monitor(&mut result, monitor, transport) {
        errors.push(format!("transport statistics: {error}"));
    }
    drop(result);
    // Recorder before the device and capture stops, as on the client: a slow
    // camera join must not eat its time.
    if let Some(recorder) = recorder.take() {
        let finalized = recorder.close_checked();
        let mut result = lock_unpoison(shared);
        result.record_paths = finalized.result.all_paths();
        result.recording = finalized.status;
        result.preview_paths = finalized
            .preview_paths
            .iter()
            .map(|path| path.display().to_string())
            .collect();
        result.cleanup_warnings.extend(finalized.warnings);
    }
    if let Some(mut audio) = audio {
        if let Err(error) = audio.stop() {
            errors.push(format!("audio backend: {error}"));
        }
    }
    if let Some(mut capture) = capture {
        if let Err(error) = capture.stop() {
            errors.push(format!("capture worker: {error}"));
        }
    }
    lock_unpoison(shared).cleanup_warnings.extend(errors);
}
