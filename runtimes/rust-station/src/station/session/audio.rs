use super::audio_receive::AudioReceiveQueue;
use super::backends::SessionAudioBackend;
use super::media::{send_audio_media, ReceiveOutcome, SessionMediaTransport};
use super::recording_clock::{AudioPace, RecordingClock};
use super::{SessionOptions, SessionResult};
use crate::audio::test_tone_pcm_into;
use crate::net::MediaKind;
use crate::protocol::{parse_audio_datagram, AudioDatagramWriter, AUDIO_UDP_PAYLOAD_SIZE};
use crate::station::av_productivity::apply_tx_audio_level_into;
use crate::station::monitor::NetworkMonitor;
use crate::station::recording_worker::SessionRecorder as DualStreamRecorder;
use crate::station::SessionError;
use std::net::SocketAddr;
use std::time::Instant;

/// The send side of a session's audio, with buffers reused from block to block.
pub(super) struct AudioSender {
    writer: AudioDatagramWriter,
    tone: Vec<u8>,
    leveled: Vec<u8>,
}

impl AudioSender {
    pub(super) fn new() -> Self {
        Self {
            writer: AudioDatagramWriter::new(),
            tone: Vec::new(),
            leveled: Vec::new(),
        }
    }
}

#[allow(clippy::too_many_arguments)]
pub(super) fn send_recv_audio_frame(
    audio: &mut SessionAudioBackend,
    media_transport: &mut SessionMediaTransport,
    peer_audio_addr: SocketAddr,
    channels: u16,
    sample_rate: u32,
    bits_per_sample: u16,
    options: &SessionOptions,
    transmit: bool,
    receive: bool,
    frame_i: u32,
    recording: &mut RecordingClock,
    result: &mut SessionResult,
    dual: &mut Option<DualStreamRecorder>,
    monitor: &mut NetworkMonitor,
    receive_queue: &mut AudioReceiveQueue,
    sender: &mut AudioSender,
) -> Result<(), SessionError> {
    let mut pace = AudioPace::Clock;
    if transmit && !options.test_signal_send() {
        let delivered = !audio.read_pcm()?.is_empty();
        if dual.is_some() {
            pace = audio.capture_pace(delivered);
        }
    }
    // Local and remote audio of one service share a position, so the files stay in step.
    let position = match dual {
        Some(_) => recording.advance(Instant::now(), pace),
        None => 0,
    };
    if transmit {
        // Test-signal TX: 689/750 Hz @ −12 dBFS (manual §4.12) when mode is send/both.
        let pcm = if options.test_signal_send() {
            let n = audio.buffer_samples().max(1);
            test_tone_pcm_into(
                &mut sender.tone,
                channels,
                sample_rate,
                bits_per_sample,
                u64::from(frame_i) * u64::from(n),
                n,
            );
            result.test_signal_applied = true;
            result.test_signal_mode = options.test_signal_mode.clone();
            result.audio_signal_active = Some(true);
            sender.tone.as_slice()
        } else {
            audio.captured_pcm()
        };
        if !pcm.is_empty() {
            let pcm = if options.tx_audio_level > 1 {
                apply_tx_audio_level_into(
                    pcm,
                    f64::from(options.tx_audio_level),
                    bits_per_sample,
                    &mut sender.leveled,
                );
                sender.leveled.as_slice()
            } else {
                pcm
            };
            if let Some(rec) = dual.as_mut() {
                rec.write_audio_at("local", position, pcm);
            }
            if send_audio_media(
                media_transport,
                frame_i.wrapping_add(1),
                pcm,
                peer_audio_addr,
                &mut sender.writer,
            )? {
                result.audio_frames_sent += 1;
                result.media_frames_sent += 1;
                monitor.note_send(MediaKind::Audio);
            } else {
                // Transient socket fault or full send buffer: the block is
                // lost like a network drop and the stream continues.
                result.audio_send_drops += 1;
                monitor.note_send_failure();
            }
        }
    }
    // The audio transport contract is one strict 1066-byte datagram per
    // quantum. Do not wait for fragments here: blocking would steal the next
    // backend-clock audio deadline.
    if receive {
        receive_audio_datagram_step(
            audio,
            position,
            media_transport,
            peer_audio_addr,
            result,
            dual,
            monitor,
            receive_queue,
        )?;
    }
    if let Some(control) = options.runtime_control.as_ref() {
        control.refresh_activity(result);
    }
    Ok(())
}

/// Datagrams admitted per audio deadline. One arrival cluster of this size
/// covers roughly 90 ms of 64-frame blocks, far beyond any queue depth.
const AUDIO_RECEIVE_DRAIN_LIMIT: usize = 64;
/// Deadlines a queue may stay above its prefill target before one block is
/// discarded to return the latency added by a late burst (about 0.7 s at
/// 64 frames / 44.1 kHz).
const AUDIO_REALIGN_PATIENCE_DEADLINES: u32 = 512;

/// Admit every audio datagram currently readable, then present at most one
/// block. Reading everything keeps arrival clustering inside the bounded
/// queue instead of turning it into loss; presenting one block per deadline
/// keeps the device clock, not the network, in charge of playout pacing.
/// This is intentionally separate from `recv_media`, whose retry loop remains
/// for the explicitly diagnostic sequential path.
#[allow(clippy::too_many_arguments)]
pub(super) fn receive_audio_datagram_step(
    audio: &mut SessionAudioBackend,
    position: u64,
    media_transport: &mut SessionMediaTransport,
    peer_audio_addr: SocketAddr,
    result: &mut SessionResult,
    dual: &mut Option<DualStreamRecorder>,
    monitor: &mut NetworkMonitor,
    receive_queue: &mut AudioReceiveQueue,
) -> Result<(), SessionError> {
    for _ in 0..AUDIO_RECEIVE_DRAIN_LIMIT {
        match media_transport.receive_kind(MediaKind::Audio)? {
            ReceiveOutcome::Datagram(datagram) => {
                admit_audio_datagram(&datagram, peer_audio_addr, result, monitor, receive_queue);
            }
            // A rejected datagram says nothing about what is queued behind it.
            ReceiveOutcome::Discarded => {}
            ReceiveOutcome::Empty => break,
        }
    }
    result.audio_sequence_resyncs += receive_queue.take_resyncs();
    if let Some(playback) = receive_queue.dequeue() {
        match audio.play_pcm(&playback) {
            Ok(false) => {}
            Ok(true) => monitor.note_local_discard(1),
            // A block that is not a whole number of local frames is a
            // malformed remote block, not a reason to end the session.
            Err(SessionError::Protocol(_)) => {
                result.audio_malformed_drops += 1;
                monitor.note_local_discard(1);
                return Ok(());
            }
            Err(error) => return Err(error),
        }
        if let Some(rec) = dual.as_mut() {
            rec.write_audio_at("remote", position, &playback);
        }
    }
    if receive_queue.realign(AUDIO_REALIGN_PATIENCE_DEADLINES) {
        monitor.realigned_buffers = monitor.realigned_buffers.saturating_add(1);
        monitor.note_local_discard(1);
    }
    Ok(())
}

fn admit_audio_datagram(
    datagram: &crate::net::ReceivedDatagram,
    peer_audio_addr: SocketAddr,
    result: &mut SessionResult,
    monitor: &mut NetworkMonitor,
    receive_queue: &mut AudioReceiveQueue,
) {
    if datagram.peer != peer_audio_addr || datagram.payload.len() != AUDIO_UDP_PAYLOAD_SIZE {
        result.audio_malformed_drops += 1;
        monitor.note_local_discard(1);
        return;
    }
    let frame = match parse_audio_datagram(&datagram.payload) {
        Ok(frame) => frame,
        Err(_) => {
            result.audio_malformed_drops += 1;
            monitor.note_local_discard(1);
            return;
        }
    };
    if !receive_queue.valid_pcm(&frame.pcm) {
        result.audio_malformed_drops += 1;
        monitor.note_local_discard(1);
        return;
    }
    let resyncs = receive_queue.resync_count();
    if !receive_queue.admit_sequence(frame.sequence) {
        monitor.note_refused(MediaKind::Audio, frame.sequence);
        return;
    }
    if receive_queue.resync_count() != resyncs {
        monitor.note_sequence_restart(MediaKind::Audio);
    }
    result.audio_frames_received += 1;
    result.media_frames_received += 1;
    monitor.note_recv(MediaKind::Audio, Some(frame.sequence));
    if receive_queue.enqueue(frame.pcm) {
        monitor.note_local_discard(1);
    }
}
