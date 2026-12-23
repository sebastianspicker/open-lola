use super::audio::{send_recv_audio_frame, AudioSender};
use super::audio_receive::AudioReceiveQueue;
use super::backends::{SessionAudioBackend, SessionCameraBackend};
use super::capture::CaptureWorker;
use super::client_cleanup::{finalize_client_session, ClientDisconnectGuard};
use super::client_media::prepare_client_media;
use super::colors::{load_shipped_colors, session_color_settings};
use super::control::{pump_control, resolve_peer_ipv4, send_queued_controls};
use super::lifecycle::{record_cached_transport_stats, record_transport_monitor};
use super::media::{should_stream_more, SessionMediaTransport};
use super::preflight::{check_video_fragment_limit, preflight_devices};
use super::recording_clock::RecordingClock;
use super::stream::run_interleaved_stream;
use super::stream_start::record_stream_start;
use super::types::{session_cancelled, stream_dims};
use super::video::{send_recv_video_frame, VideoReceiveQueue};
use super::PeerRole;
use super::{SessionOptions, SessionPhase, SessionResult};
use crate::config::{ColorSettings, MediaTransportKind, StationSettings};
use crate::net::Udp;
use crate::protocol::FrameReassembler;
use crate::station::monitor::NetworkMonitor;
use crate::station::recording_worker::SessionRecorder as DualStreamRecorder;
use crate::station::SessionError;
use crate::video::BayerPattern;
use std::net::SocketAddr;
use std::time::Instant;

mod extras;
mod negotiation;

#[allow(clippy::too_many_arguments)]
pub(super) fn client_session(
    settings: &StationSettings,
    options: &SessionOptions,
    result: &mut SessionResult,
    timeout: f64,
    peer_control: u16,
    peer_audio: u16,
    peer_video: u16,
    peer_host: &str,
) -> Result<(), SessionError> {
    let mut monitor = NetworkMonitor::new();
    let bind = &settings.network.bind_ip;
    let fixed_media_ports = !options.is_loopback();
    let control_bind_port = settings.network.control_port * u16::from(fixed_media_ports);
    let client_ctrl =
        Udp::bind(bind, control_bind_port).map_err(|e| SessionError::Transport(e.to_string()))?;
    SessionError::from_socket_timeout(client_ctrl.set_timeout(0.01))?;
    let deadline_scheduled = options.interleaved_av || options.persistent || !options.is_loopback();
    let audio_period = f64::from(settings.audio.buffer_samples.max(1))
        / f64::from(settings.audio.sample_rate.max(1));
    // A scheduler receive step must be bounded well below an audio callback.
    // Npcap's vendor capture timeout remains outside UDP socket control.
    let media_timeout = if deadline_scheduled {
        (audio_period / 2.0).clamp(0.000_1, 0.001)
    } else {
        timeout
    };
    let peer_addr = resolve_peer_ipv4(peer_host, peer_control)?;
    let peer_video_addr = SocketAddr::new(peer_addr.ip(), peer_video);
    let peer_audio_addr = SocketAddr::new(peer_addr.ip(), peer_audio);
    let requested_npcap = options
        .media_transport
        .unwrap_or(settings.network.media_transport)
        == MediaTransportKind::Npcap;
    if session_cancelled(options) {
        return Err(SessionError::PeerDisconnect(
            "session cancelled before negotiation".into(),
        ));
    }
    // A device or format failure is reported locally before anything is sent.
    check_video_fragment_limit(settings, options)?;
    preflight_devices(settings, options)?;
    if let Some(control) = options.runtime_control.as_ref() {
        control.set_activity(result);
    }
    let colors: Option<ColorSettings> = session_color_settings(options, load_shipped_colors);
    let mut disconnect_guard = ClientDisconnectGuard::new(&client_ctrl, peer_addr, settings)?;
    let negotiated = negotiation::negotiate_client(
        settings,
        options,
        result,
        &mut disconnect_guard,
        timeout,
        &mut monitor,
    );
    let negotiation::ClientNegotiation::Accepted {
        remote_video_bpp,
        capabilities,
    } = negotiated.inspect_err(|_| disconnect_guard.release(&mut result.messages_sent))?
    else {
        return Ok(());
    };
    // The peer has accepted QUICKCONN. Acquire the media plane now, keeping
    // the ACK-to-first-media interval limited to socket/adapter setup and the
    // audio start. Before this point the client owns control only.
    let mut prepared = match prepare_client_media(
        settings,
        options,
        peer_addr,
        fixed_media_ports,
        media_timeout,
        requested_npcap,
    ) {
        Ok(prepared) => prepared,
        Err(preparation) => {
            let (error, mut prepared) = *preparation;
            let mut dual = None;
            let mut record_paths = Vec::new();
            let mut preview_paths = Vec::new();
            let mut capture_worker = None;
            let mut direct_camera = None;
            let (outcome, cleanup) = finalize_client_session(
                Err(error),
                &mut dual,
                &mut record_paths,
                &mut preview_paths,
                &mut result.recording,
                &mut capture_worker,
                &mut direct_camera,
                &mut prepared.audio,
                &mut prepared.transport,
                &client_ctrl,
                &mut disconnect_guard,
                settings,
                peer_addr,
            );
            if let Some(transport) = prepared.transport.as_ref() {
                record_cached_transport_stats(result, transport.stats());
            }
            negotiation::apply_cleanup_result(result, cleanup);
            return outcome;
        }
    };
    let mut audio = prepared
        .audio
        .take()
        .expect("successful media preparation starts audio");
    let mut media_transport = prepared
        .transport
        .take()
        .expect("successful media preparation opens transport");
    result.audio_backend = audio.name().into();
    record_stream_start(result, &mut monitor, settings, options, requested_npcap);
    result.capabilities = capabilities;
    result.states.push("STREAMING".into());

    let mut resources = ClientStreamResources::default();
    let primary = extras::request_control_extras(settings, options, result, &mut disconnect_guard)
        .and_then(|()| {
            run_client_stream(
                settings,
                options,
                result,
                &client_ctrl,
                peer_addr,
                peer_audio_addr,
                peer_video_addr,
                remote_video_bpp,
                colors,
                &mut audio,
                &mut media_transport,
                &mut monitor,
                &mut resources,
            )
        });

    result.audio_device_xruns = audio.xruns();
    let mut record_paths = Vec::new();
    let mut audio = Some(audio);
    let mut media_transport = Some(media_transport);
    let (cleanup_outcome, cleanup) = finalize_client_session(
        primary,
        &mut resources.dual,
        &mut record_paths,
        &mut result.preview_paths,
        &mut result.recording,
        &mut resources.capture_worker,
        &mut resources.direct_camera,
        &mut audio,
        &mut media_transport,
        &client_ctrl,
        &mut disconnect_guard,
        settings,
        peer_addr,
    );
    result.record_paths = record_paths;
    if let Some(transport) = media_transport.as_ref() {
        record_cached_transport_stats(result, transport.stats());
    }
    negotiation::apply_cleanup_result(result, cleanup);
    cleanup_outcome
}

#[derive(Default)]
struct ClientStreamResources {
    dual: Option<DualStreamRecorder>,
    capture_worker: Option<CaptureWorker>,
    direct_camera: Option<SessionCameraBackend>,
}

#[allow(clippy::too_many_arguments)]
fn run_client_stream(
    settings: &StationSettings,
    options: &SessionOptions,
    result: &mut SessionResult,
    control_socket: &Udp,
    peer: SocketAddr,
    peer_audio: SocketAddr,
    peer_video: SocketAddr,
    remote_video_bpp: u32,
    colors: Option<ColorSettings>,
    audio: &mut SessionAudioBackend,
    transport: &mut SessionMediaTransport,
    monitor: &mut NetworkMonitor,
    resources: &mut ClientStreamResources,
) -> Result<(), SessionError> {
    control_socket
        .set_timeout(0.001)
        .map_err(|error| SessionError::Transport(error.to_string()))?;
    let use_jpeg = settings.video.compression
        || result
            .capabilities
            .get("COMP")
            .and_then(serde_json::Value::as_i64)
            .unwrap_or(0)
            == 1;
    result.compression_used = use_jpeg;
    let n_frames = options.stream_frames.max(1);
    result.stream_frames = n_frames;
    let (stream_w, stream_h) = stream_dims(settings.video.width, settings.video.height, options);
    let packet_size = settings.network.video_packet_size as usize;
    resources.dual = DualStreamRecorder::for_session(settings, options);
    let scheduled = options.interleaved_av
        || options.persistent
        || matches!(
            PeerRole::parse(&options.peer_mode),
            Ok(PeerRole::Loopback | PeerRole::Remote)
        );
    configure_client_capture(
        settings,
        options,
        result,
        packet_size,
        stream_w,
        stream_h,
        colors.clone(),
        use_jpeg,
        scheduled,
        resources,
    )?;
    audio.start_with_empty_capture()?;
    let mut video_reassembler = FrameReassembler::strict_video();
    let mut audio_queue = AudioReceiveQueue::new(settings);
    let mut video_queue = VideoReceiveQueue::new(
        settings.network.video_receive_queue_depth,
        settings.network.video_receive_prefill,
    );
    if scheduled && use_jpeg {
        video_queue = video_queue.with_decoder(stream_w, stream_h, remote_video_bpp);
    }
    let started = Instant::now();
    // The report facts below are recorded however the stream ended.
    let stream = if scheduled {
        run_interleaved_stream(
            resources.capture_worker.as_mut(),
            Some(audio),
            transport,
            settings,
            options,
            result,
            n_frames,
            started,
            peer_audio,
            peer_video,
            control_socket,
            peer,
            use_jpeg,
            remote_video_bpp,
            stream_w,
            stream_h,
            &mut resources.dual,
            monitor,
            &mut audio_queue,
            &mut video_reassembler,
            &mut video_queue,
            None,
        )
    } else {
        run_sequential_client_stream(
            settings,
            options,
            result,
            control_socket,
            peer,
            peer_audio,
            peer_video,
            remote_video_bpp,
            colors.as_ref(),
            audio,
            transport,
            monitor,
            resources,
            n_frames,
            started,
            packet_size,
            stream_w,
            stream_h,
            use_jpeg,
            &mut audio_queue,
            &mut video_reassembler,
            &mut video_queue,
        )
    };
    if let Err(error) = record_transport_monitor(result, monitor, transport) {
        result
            .cleanup_warnings
            .push(format!("transport statistics: {error}"));
    }
    negotiation::set_client_phase(options, SessionPhase::Stopping);
    stream
}

#[allow(clippy::too_many_arguments)]
fn configure_client_capture(
    settings: &StationSettings,
    options: &SessionOptions,
    result: &mut SessionResult,
    packet_size: usize,
    width: u32,
    height: u32,
    colors: Option<ColorSettings>,
    use_jpeg: bool,
    scheduled: bool,
    resources: &mut ClientStreamResources,
) -> Result<(), SessionError> {
    if !options.stream_tx_video || options.audio_only {
        return Ok(());
    }
    let mode = SessionCameraBackend::synthetic_mode(settings, result.camera_mode_id.clone());
    if scheduled {
        let worker = CaptureWorker::start(
            settings,
            options,
            mode,
            packet_size,
            width,
            height,
            colors,
            BayerPattern::parse(&options.bayer_pattern).unwrap_or(BayerPattern::Bggr),
            use_jpeg,
        )?;
        result.camera_backend = worker.name().into();
        result.camera_frame_rate = worker.frame_rate();
        resources.capture_worker = Some(worker);
    } else {
        let camera = SessionCameraBackend::open(settings, options, &mode)?;
        result.camera_backend = camera.name().into();
        result.camera_frame_rate = camera.frame_rate();
        resources.direct_camera = Some(camera);
    }
    if let Some(control) = options.runtime_control.as_ref() {
        control.set_activity(result);
    }
    Ok(())
}

#[allow(clippy::too_many_arguments)]
fn run_sequential_client_stream(
    settings: &StationSettings,
    options: &SessionOptions,
    result: &mut SessionResult,
    control: &Udp,
    peer: SocketAddr,
    peer_audio: SocketAddr,
    peer_video: SocketAddr,
    remote_bpp: u32,
    colors: Option<&ColorSettings>,
    audio: &mut SessionAudioBackend,
    transport: &mut SessionMediaTransport,
    monitor: &mut NetworkMonitor,
    resources: &mut ClientStreamResources,
    n_frames: u32,
    started: Instant,
    packet_size: usize,
    stream_w: u32,
    stream_h: u32,
    use_jpeg: bool,
    audio_queue: &mut AudioReceiveQueue,
    video_reassembler: &mut FrameReassembler,
    video_queue: &mut VideoReceiveQueue,
) -> Result<(), SessionError> {
    let mut audio_sender = AudioSender::new();
    let mut frames = 0;
    if (options.stream_tx_video || options.stream_rx_video) && !options.audio_only {
        while should_stream_more(frames, n_frames, started, options.duration_sec, options) {
            if client_control_disconnect(control, peer, settings, options, result)? {
                break;
            }
            send_recv_video_frame(
                resources.direct_camera.as_mut(),
                transport,
                peer_video,
                video_reassembler,
                packet_size,
                stream_w,
                stream_h,
                remote_bpp,
                settings.video.width,
                settings.video.height,
                settings.video.jpeg_quality,
                settings.video.bayer,
                options,
                colors,
                BayerPattern::parse(&options.bayer_pattern).unwrap_or(BayerPattern::Bggr),
                use_jpeg,
                frames,
                result,
                &mut resources.dual,
                monitor,
                control,
                peer,
                settings,
                video_queue,
            )?;
            if result.peer_disconnected() {
                break;
            }
            frames += 1;
        }
    }
    if options.stream_tx_audio || options.stream_rx_audio {
        let mut recording_clock = RecordingClock::new(super::stream::audio_period(settings));
        for sequence in 0..frames.max(n_frames) {
            if client_control_disconnect(control, peer, settings, options, result)? {
                break;
            }
            send_recv_audio_frame(
                audio,
                transport,
                peer_audio,
                settings.audio.channels,
                settings.audio.sample_rate,
                settings.audio.bits_per_sample,
                options,
                options.stream_tx_audio,
                options.stream_rx_audio,
                sequence,
                &mut recording_clock,
                result,
                &mut resources.dual,
                monitor,
                audio_queue,
                &mut audio_sender,
            )?;
            if result.peer_disconnected() {
                break;
            }
        }
    }
    Ok(())
}

fn client_control_disconnect(
    control: &Udp,
    peer: SocketAddr,
    settings: &StationSettings,
    options: &SessionOptions,
    result: &mut SessionResult,
) -> Result<bool, SessionError> {
    send_queued_controls(control, peer, settings, options, result)?;
    pump_control(
        control,
        peer,
        settings,
        result,
        options.runtime_control.as_ref(),
        None,
    )
}
