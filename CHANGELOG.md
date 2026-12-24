# Changelog

Notable changes, newest first. Open LoLa does not publish releases; these
entries describe the state of the repository.

## Unreleased

- New logo, app icon and wordmark: one note with two stems, the notation for two players on the
  same note. The icon is drawn at every size from its vector source.
- The macOS app is redesigned. A side column shows the four steps and all tools at once, a band
  above the steps shows both ends and lights up while a run is live, and yellow only ever means
  "go" or "live". Colours are neutral instead of warm, texts are larger, and labels and messages
  are in plain words. Command-1 to Command-4 open the steps.
- The web demo has the same look and wording.
- Rust station recordings: only blocks that the sound card really lost become silence. A slow
  card, a short stall or a driver with large buffers no longer puts holes into the WAV files.
- Rust station: a run with `--frames` that the peer ends early fails and names what is missing;
  a run without a frame limit fails when the peer leaves before any of its media arrived.
- Rust station: a waiting listener stays reachable after a network fault during a connection
  attempt, answers a refused request once, and judges the picture size the peer asks for.
- Rust station: XIMEA sessions use the saved frame rate up to the mode's maximum, and a mode
  named by a session profile brings its picture size along.
- Rust station: `video.incomplete_frame_threshold_pct` is gone; an incomplete picture is never
  shown. Settings files that contain it still load.
- Rust station: a chat kept for the next start is kept again when that start fails, and a raw
  picture that begins like a JPEG no longer ends a recording.
- Direct-peer setup repeats a message whose answer does not come, so one lost datagram no longer
  ends the session; both peers need this revision.
- A direct peer that is started again while the other one still waits connects instead of ending on
  the other's repeats, waits for a peer that is still off, and discards audio of an earlier session.
- A direct-peer run keeps its report when the network is gone at its end, and no longer sends the
  other computer the UID of a device that failed.
- LoLa handshakes wait for a computer that cannot be reached yet, also with their first message.
- LoLa raw-link receive keeps only the peer's media packets, so one other packet no longer costs the
  report; mixed PCAPNG recordings are read as far as their Ethernet interfaces go.
- UltraGrid and JackTrip senders no longer report the time a camera needs to start as lost audio.
- A JackTrip session whose audio fails ends its video at once instead of at the planned end.
- Generated UltraGrid and JackTrip plans run for the planned duration, and JackTrip plans send audio
  both ways.
- JackTrip playout with a queue depth above 2 has room for its own latency correction.
- `madi-full-duplex-run` survives forged frame numbers and does not count the packets of a restarted
  host as reordered.
- A direct-peer responder that refuses a session tells the initiator why. The supervisor report
  holds the reason (`refusalReason`), and the macOS app shows the last error lines of a failed peer.
- `direct-p2p-session-run` refuses options that the chosen mode does not use.
- Every `open-lola` command answers `--help` and `help <command>` without running.
- `rx-buffer-benchmark-run` and `osc-cue-run` refuse unknown and repeated options.
- macOS app meters show true levels with one bar per channel, the first 8 of them; the monitor
  gain control is gone, as it changed only the picture. Short peaks between two updates show.
- macOS packet monitor filters and searches the whole capture and says when it shows only the
  first 100 matching packets.
- macOS app asks before Quit or menu Stop ends a run, also when the main window is closed.
- macOS preview fails with a reason when the camera or input device is lost or reports an error,
  and starts nothing again by itself.
- macOS app counts elapsed time from the start of the run.
- macOS app titles the connector evidence box by connector and shows only that connector's fields.
- macOS app has an "Open preview window" button under Streams, VoiceOver readings for each meter
  bar, and peak lines that fall in steps with Reduce Motion.
- macOS app no longer has settings fields for SSH launch, which it did not offer.
- macOS app calls its direct-peer mode a local rehearsal and shows the commands for two Macs once
  their addresses and devices are set.
- macOS app shows a valid report without a `PASS` as completed with partial evidence, not as
  failed, and says when a run or a validation was stopped or failed.
- macOS app keeps the logs of the run when you validate; validation writes its own log files.
- macOS app no longer starts the camera or microphone after the preview was closed.
- macOS app keeps a chosen device that is not connected and never stores one you did not pick.
- macOS app Settings check values on Save as a start does, keep what you typed and write only
  what changed. A setting that the main window changed meanwhile is taken over; one changed in
  both places is named before anything is saved.
- macOS app repairs only the wrong stored fields, and names unreadable ports and choices.
- macOS app derives LoLa compression from the video payload and no longer offers JPEG XS there.
- macOS app writes the run token owner-only and replaces nothing that is not its own token.
- macOS app treats a stored SSH execution mode as local and reports one error when nothing
  could be started.
- macOS report validators refuse a `PASS` whose counters, durations, hashes, route or rig
  values contradict it, and name the field and the value; old reports still load.
- A faster-than-LoLa report is no `PASS` with more than 100 ppm of clock drift.
- macOS receive-buffer, end-to-end and recording reports are no `PASS` with overruns, dropped or
  late packets, counted allocations on the audio path, or a requested medium that is missing.
- macOS `hardware-validation-run` leaves routes unmeasured and writes `partial` at best: it has
  no input for a UDP route report.
- macOS `drift-plc-run` and `hardware-validation-run` no longer ask for `--duration-seconds`,
  which they never used.
- macOS `audio-loopback-run` prints the latency-profile warning and what the input device does
  not meet.
- The proof-bundle check takes a `PARTIAL` recording report whose sound and picture are both
  complete, as no run reports `PASS`, and no longer expects network blocks in an audio loopback.
- Removed the JackTrip and UltraGrid comparison scripts (`tools/run-local-*-rxtx-*`,
  `tools/compare-local-*` and `tools/stress-local-*`), which could not pass, and the client
  wrappers and helpers in `tools/` that only they used.
- The web demo keeps the open workspace when the skip link is used, no longer shows recording
  and chat, which the macOS app does not have, and takes an address on phones whose keypad has
  no dot.
- macOS `native-app-runtime-smoke` attests nothing about an app, and its report is `synthetic`.
- macOS `field-runtime-proof-run` takes the install target label from the packaging report,
  no longer invents a device inventory ID and does not attest CLI authority.
- macOS `release-hardening-run` reads and validates the reports beside its output and counts no
  script or audit as done.
- macOS `hardware-validation-run`: `--field-run-report` takes a measured end-to-end report; a
  plain ID or `--duration-seconds` no longer makes the field run pass.
- macOS `open-source-release-readiness-run` checks the release manifest and boundary policy and
  asks for dated sign-off lines in the manifest.
- macOS debug traces keep the first and last events and say how many are left out.
- macOS faster-than-LoLa closure reports leave the figures out when nothing was compared.
- macOS LoLa live reports count the datagrams of the whole session.
- macOS `drift-plc-run`: the report says its values are modelled, takes duration and callback
  times from the route report and is never PASS; the certification refuses it, also older ones.
- macOS `integrated-av-run` leaves callback times, frame-order counts, stale frames and the run
  window empty instead of writing constants.
- macOS `integrated-profile-run`: a failed input gives a written report with verdict `fail` and a
  non-zero exit; unmeasured jitter and latency costs stay empty.
- macOS `e2e-benchmark-run` refuses a duration longer than its inputs and a latency report
  without an audio mode.
- macOS RX buffer benchmark: labelled as modelled, jitter no longer includes the packet period,
  adaptive rows state the highest target reached, and no underruns are claimed.
- macOS reports leave allocation counts empty where nothing counts allocations.
- macOS performance audit: memory bandwidth is per modelled second, and a missing session
  profile is named.
- macOS JackTrip connector: `--jacktrip-queue-depth` now sets how many blocks (1 to 64) the
  receive playout holds back; before, it changed nothing.
- macOS UltraGrid connector: a live run refuses `--ultragrid-control` other than `disabled`.
- macOS UltraGrid, JackTrip and LoLa senders try a packet again that the system refused for a
  moment, instead of losing the block or the whole picture.
- macOS UltraGrid preview shows raw video also with another `--ultragrid-video-payload-type`.
- macOS connector commands name options that have no effect in a `NOTICE` line.
- macOS NMP preflight probes only programs a run starts: for JackTrip with video `uv`,
  and no longer `jacktrip`.
- macOS UltraGrid and JackTrip reports: a peer that restarts with a new SSRC no longer shows
  as thousands of lost packets.
- macOS UltraGrid receiver: each packet is decrypted and parsed once, with one key per session.
- macOS UltraGrid and JackTrip receivers play each audio block once and in order, and
  keep to one sender: a concrete `--peer`, else the first one, replaced after 10 s of
  silence.
- macOS UltraGrid receiver: with encryption configured, unencrypted media are refused.
  Direct-peer `rx` and `tx-rx` need a concrete `--peer`.
- macOS UltraGrid and JackTrip reports count the whole session. A duration-bounded
  receiving run fails when nothing usable arrives or more than 5 % of the blocks or
  frames fail; a partial first or last video frame no longer fails it.
- macOS UltraGrid and JackTrip connectors: paced sessions send at the nominal rate
  instead of about half of it. A sender that wakes late catches up, and with an audio
  device every captured block is sent.
- macOS UltraGrid connector: audio and video are sent from separate threads, so
  camera or frame trouble no longer holds up or ends the audio; it is a `FAIL` with
  its cause in `runtimeError`.
- macOS UltraGrid and JackTrip connectors: a `--peer` name is resolved to one IPv4
  address before anything is opened, and a name without one is refused.
- macOS JackTrip connector: the header time stamp counts microseconds from the wall
  clock at the start, and the sender's memory no longer grows with the session.
- macOS UltraGrid connector: video sessions longer than 4,194,303 frames go on;
  an unsupported `--video-bpp`, or FEC for a frame above 8191 fragments, is refused
  before the start.
- macOS UltraGrid plans list only the devices and sources that the role uses.
- macOS connector sessions: Ctrl-C and SIGTERM end the session like its normal end, with a
  report (`outcome` `stopped`); a second signal ends it at once.
- macOS JackTrip connector: sends the JackTrip stop packet and ends on the peer's.
- macOS connector sessions: `uv` exiting early is reported at once, a signal is
  named as such, and a process left behind no longer holds the run open.
- macOS UltraGrid and JackTrip reports have an `outcome`, like LoLa.
- macOS: `--media-packets` above 1,000,000,000 is refused.
- macOS connection and NMP plans: LoLa and UltraGrid use the same ports on both
  sides, the remote LoLa side is the responder, and LoLa commands keep
  `--audio-capture` and `--audio-playback`.
- macOS NMP runs: a failing endpoint is reported beside the others, a failed
  preflight starts nothing, a `FAIL` run exits 1, plan and preflight are written
  first, and `--video-display appkit` no longer hangs.
- macOS NMP preflight: `PASS` needs a probe that ran; otherwise it is `PARTIAL`.
- macOS NMP plans: JackTrip video uses the same port on both sides, and a preflight
  for JackTrip without video no longer needs UltraGrid's `uv`.
- macOS child process logs above 1 MiB keep their first and last 512 KiB and say how
  much is missing; a child that exited early no longer keeps a core busy.
- macOS `lighting-gate-run`: the report claims no measurement, the destination and
  universe are checked, and Art-Net universe 0 is accepted.
- macOS OSC cue tools: the external peer is recorded as the operator's statement,
  the duration is measured, `--count` is 1 to 10000, and foreign datagrams are
  ignored.
- macOS `atem-readonly-probe`: a closed TCP port is reported as `refused`.
- macOS MADI run: a stall, a late start or a restart of one host costs only the blocks
  of that time; before, playout could stay beside the peer's stream for the rest of
  the run. `metrics.playoutReanchors` counts the moves.
- macOS LoLa raw-link receive (`lola-raw-link-rx-run`) reads the captured packets at the
  right place and can receive.
- macOS LoLa sessions and plans have no raw-link options any more (`--raw-link-interface`,
  `--source-mac`, `--destination-mac` and their `--local-`/`--remote-` forms); there they sent
  only generated frames. Use `lola-raw-link-tx-run` and `lola-raw-link-rx-run`.
- macOS LoLa raw link: a full interface queue drops the frame instead of ending the
  run, and an open error names its cause.
- macOS LoLa capture decoder: ARP, IPv6 and TCP are counted as non-UDP, not as
  errors; PCAPNG captures of other link types than Ethernet are refused.
- macOS LoLa tools: an option without effect is named; raw RX takes `--max-frames`
  (old name `--frames`) and uses `--channels`.
- macOS LoLa connector: camera trouble no longer ends a session; audio goes on, the
  camera is restarted, and a picture that never came or did not return is a `FAIL`.
- macOS LoLa connector: a late sender sends all audio still in its capture buffer
  instead of keeping only the newest block.
- macOS LoLa connector: paced audio and test video keep their rate when the sender
  wakes late.
- macOS LoLa connector: without `--audio-capture` a live session sends silence, in
  blocks of `--frames`, instead of a loud test ramp.
- macOS LoLa connector: received audio is played in order; gaps, late and repeated
  blocks are counted.
- macOS LoLa connector: a receiving session runs for its whole duration, and a bad
  datagram is counted instead of costing the report.
- macOS LoLa connector: a receive timeout reports what did arrive.
- macOS LoLa connector: channel and frame combinations that do not fit one audio
  datagram are refused before the handshake.
- macOS LoLa connector: a repeated video header no longer loses the frame in progress.
- macOS LoLa connector: raw8 camera video needs 8 bpp and uses the full grey range.
- macOS LoLa connector: TCP control (`--control-transport tcp`) is removed; LoLa
  control is UDP.
- macOS LoLa connector: either side may start first; the initiator repeats its
  messages until `--handshake-timeout` (new, default 30 s), and the session time
  starts after the handshake.
- macOS LoLa connector: stray datagrams and repeated status checks no longer end
  the handshake; a REJECT or DISCONNECT ends it with the peer's reason.
- macOS LoLa connector: a second session on a used control port fails with "UDP
  port 7000 is in use" instead of sharing it.
- macOS connector sessions: `--duration-seconds` is limited to 30 days.
- macOS recording: a folder that holds audio or video, or any file the recorder did
  not write, is never replaced; if it changes during a take, the take goes to a new
  folder beside it.
- macOS recording: the target folder is checked for write access before the take. If
  its volume is full or gone afterwards, the take is saved to the temporary folder;
  the error names where it is.
- macOS recording: the duration counts from the first audio or picture, so a slow
  device start no longer shortens a take.
- macOS recording: a failed device stop keeps the take; a lost audio device or a
  changed sample rate ends it early; short takes are reported as `partial`.
- macOS recording: video is captured as BGRA, ends with the reason when no frame can
  be read, and keeps its start at the frame limit.
- macOS recording reports: the duration is measured, unmeasured values are left out,
  a run without captured media is `synthetic`, and a PASS needs recorded media.
- macOS recording: `manifest.json` in the take folder names the sample format,
  channels, picture size and frame rate.
- macOS video receive: incomplete frames of many streams no longer hang the receiver,
  and a sender that restarted its frame numbers is picked up after 30 frames.
- macOS peers: frames the sender drops itself are no longer counted as lost by the
  receiver.
- macOS JPEG XS builds: codestreams of another size or layout are refused, and a
  malformed one no longer trips an assertion.
- macOS cameras (peers, LoLa): the requested format is held until the camera runs;
  peers end with an error naming both sizes if another size arrives.
- macOS preview window: it reacts to mouse and keyboard, and stays closed once closed.
- macOS `video-capture-run --verdict pass` can succeed; `frameAge` is per frame and
  left out when the camera clock is not the host clock.
- macOS `video-transport-run`: no limit of 3,600 frames; `durationSeconds` is measured,
  lost and rejected datagrams are recorded instead of ending the run, and `frameAge`
  is measured on loopback and left out elsewhere.
- macOS `video-transport-run`: `--frame-rate` must be between 1 and 240.
- macOS: only devices named after Blackmagic products count as Blackmagic targets.
- macOS `audio-loopback-run`: the channel maps are applied, float32 is the default,
  int16 and duplicate channels are refused, and underruns and overruns come from
  the real audio path.
- macOS `audio-loopback-run`: a buffer size the device does not keep ends the run;
  the report gains `deviceMode`.
- macOS `madi-full-duplex-run`: either host may start first (new `--peer-timeout`,
  default 30 s).
- macOS `madi-full-duplex-run`: the wait after the last block no longer counts
  hundreds of underruns.
- macOS MADI receive: a clock offset between hosts no longer raises the adaptive
  buffer, and far-future packets no longer block the receiver.
- macOS peers: playout no longer drops blocks for minutes with drifting clocks or a
  late first packet (`direct` and `small` RX profiles).
- macOS: audio goes on when Core Audio moves a callback to another thread.
- macOS peers: a lost audio device, a changed sample rate or 3 s without callbacks
  end the session on both sides; the report names the device.
- macOS `direct-p2p-session-run`: a report with verdict `FAIL` gives exit code 1, and
  neither `--verdict` nor a stop turns it into another verdict.
- macOS: a device's sample rate and buffer size are restored even when the other
  device cannot be cleaned up; a new start never overwrites settings still owed.
- macOS: `--sample-format int16` is refused for live audio devices; use float32.
- macOS JackTrip, UltraGrid and LoLa playout: latency that built up shrinks again.
- macOS loopback and recording: callback memory is kept when an IOProc cannot be
  destroyed.
- macOS: a full capture ring is no longer counted as invalid input.
- macOS: a device removed while devices are listed no longer breaks the list.
- macOS peer reports: `audioRXBuffer` carries real underruns and overruns and leaves
  out the counters that are not measured.
- macOS NAT routes: a relay registration or a last rendezvous answer that is lost no
  longer breaks the run; a refused send no longer ends it.
- macOS `nat-rendezvous-forwarder-run`: the forwarder stays up until the timeout.
- macOS NAT commands: unusable `--peer-id` values and more than two relay peers are
  refused.
- macOS NAT routes: the direct round trip is timed against the keepalive answered.
- macOS peers: capability messages of large channel counts arrive.
- macOS network diagnostics: total ping loss and silent traceroute hops are results,
  no longer time-outs.
- macOS `--aoip-sdp-input`: an SDP with another audio format or packet time than the
  session is refused; written SDP files use CRLF.
- macOS: AoIP reports with stress packet loss cannot pass.
- macOS: the end of a child process's output is no longer lost.
- macOS `udp-pcm-loopback-run` and NAT routes: each echo is timed against its own
  probe and sending no longer waits for echoes, so RTT and loss hold on long routes.
- macOS `udp-pcm-loopback-run`: echoes are waited for 1 s; the looper counts its
  duration from the first probe; late echoes are reported as `lateEchoPackets`.
- macOS `udp-pcm-loopback-run`: a duplicated echo no longer discards the report, a
  port without listener is counted, and out-of-range numbers are refused.
- macOS `udp-pcm-route-run`: packet age is relative to the fastest packet within 5 s,
  so neither the origin nor the drift of two computers' clocks counts as delay.
- macOS `udp-pcm-route-run` receiver: waits up to 30 s for the sender before its
  window starts, and ignores senders other than a numeric `--peer`.
- macOS peer reports: loss, late and duplicate packets are counted per fragment, so
  healthy video is no longer reported as late and lost fragments are no longer hidden.
- macOS peers: the camera starts before the audio device; underruns and capture drops
  from start-up and from the closing exchange are no longer reported.
- macOS AES67: lost RTP packets, including long outages, appear in `packetsLost`; line
  changes are reported as `rtpDiscontinuities` and prevent PASS.
- macOS peers send their real underruns, overruns and dropped video frames to the other
  side; `remoteUnderruns`, `remoteOverruns` and `remoteVideoFramesDropped` were always 0.
- macOS peer reports: `cameraWarmupWaits` counts only until the first camera frame.
- macOS: an empty datagram no longer stops the RTP receive drain early.
- macOS two-peer runs wait until the responder is ready, also over SSH; the
  default `--readiness-delay-ms` limit is now 5 s locally and 20 s over SSH.
- macOS two-peer runs may last up to 24 hours; longer ones are refused before
  anything starts.
- macOS two-peer supervisor: a failed peer gives verdict FAIL and exit code 1.
- macOS `external-connector-session-run` exits 1 when the verdict is FAIL.
- macOS app: a run is shown as failed when its report records a failure or is
  missing.
- macOS peers: a side that fails during media tells the other side, which ends;
  a repeated or invalid control message no longer ends a running session.
- macOS peer reports note when the peer was silent at the end of a run.
- macOS mesh runtime smoke: failed routes are named and give verdict FAIL.
- macOS: run folders with ".json" in their name keep a working receive-proof path.
- Rust ALSA: the device ring is kept small and a capture backlog is dropped, so a
  stall no longer adds lasting latency.
- Rust ALSA: a briefly full output drops a block instead of ending the session;
  capture timeouts are counted.
- Rust PortAudio/ASIO: one buffer of latency is requested instead of 10 ms, and
  the result reports `audio_input_latency_ms` and `audio_output_latency_ms`.
- Rust PortAudio/ASIO: a driver buffer longer than `buffer_samples` no longer
  loses captured audio.
- Rust Windows GUI: a second connect works with ASIO, and "Refresh devices"
  finds interfaces switched on later.
- Rust Media Foundation: rates within 0.5 % of `--fps` are accepted, reported as
  `camera_frame_rate`.
- Rust sessions: a camera that delivers no frame for 3 s ends the session.
- Rust GUI: unreadable cameras are shown with their reason and cannot be chosen.
- Rust GUI: typed addresses and recording choices take effect without "Apply
  IPs"; an empty remote address is refused instead of becoming 127.0.0.1.
- Rust GUI: settings files can be loaded and saved, and `ui` takes `--settings`.
- Rust GUI: a failed session says why, and received chat is shown.
- Rust GUI: chat that cannot be sent is refused instead of shown as sent.
- Rust GUI: LIVE is shown only while media streams, and the received picture
  also while test signals are on.
- Rust GUI: the two tabs keep their address and SID and are locked during a
  session.
- Rust GUI: the "continuous" box, the "frames" slider and the layout buttons,
  which had no effect, are gone; "Priority high" is disabled where unsupported.
- Rust GUI: the live report shows the frames sent.
- Rust `decode-pcap`: audio packets are counted per sender instead of using up the
  frame limit, and control messages are no longer counted as malformed.
- Rust V4L2: drivers with up to 32 buffers work, and cameras sort by number.
- Rust Npcap sessions: video that this side does not receive is filtered out and
  no longer starves audio.
- Rust sessions: passing receive faults are tolerated for 2 s, like send faults.
- Rust cameras use the newest ready frame, so video latency no longer grows;
  frames above the configured rate are dropped.
- Rust: the +6 dB level also works at 24 and 32 bit, diagnostic audio follows the
  block size, and the test tone changes once a second without phase jumps.
- Rust network monitor: jitter follows RFC 3550, `drops` is lost plus late, rates
  cover the last 2 s, and there are new `lost`, `late`, `send_failures`,
  `local_discards`, `video_sent_fps` and `audio_sent_fps` fields.
- Rust Windows CLI: closing the console, logoff and shutdown wait up to 4 s for
  the run to end.
- Rust: a raw mosaic sent without auto-Bayer keeps its colours when scaled.
- Rust CLI: `connect`, `listen` and `station` use the saved audio and video
  settings instead of demo defaults.
- Rust CLI: with XIMEA, `--width`, `--height`, `--fps` and `--bpp` are no longer
  overridden by the catalog mode; `connect` and `listen` take `--camera-mode-id`.
- Rust settings: frame rate, picture size and bits per pixel are limited to what
  the protocol carries; a saved 16 or 32 bpp is read as 8 or 24.
- Rust Npcap sessions refuse a packet size above 1472.
- Rust sessions: `--test-signal-mode receive` no longer replaces the camera.
- Rust ALSA: a non-zero `input_offset` is refused.
- Rust CLI: `station` reports who stopped it; interactive `ui` uses the backend
  flags and refuses `--timeout` and `--frames`.
- Rust: a broken `.ssn` file reports its JSON error.
- Rust sessions: a side that fails or is stopped during the handshake tells the
  other one.
- Rust CLI: `connect` and `listen` send no bounce-back, chat or test-signal
  requests unless `--extras` is given; with it, bounce-back is switched off at
  the end. The GUI sends them in loopback mode only.
- Rust listener: an unusable Npcap adapter refuses the peer before the session,
  and a lost acknowledgement or rejection is sent again.
- Rust loopback runs work with a profile that names LAN addresses.
- Rust CLI: `status` finds its local address, repeats its request and takes
  `--control-dialect`; the GUI check repeats its request too.
- Rust `check-remote`: only an echo reply or a TCP answer counts as reachable,
  unmeasured times are empty, and the macOS ping wait is in milliseconds.
- Rust OSC15 chat and reject text is no longer percent-decoded.
- Rust CLI: `connect` and `listen` without `--frames`, `--duration` or
  `--continuous` run until Ctrl-C or the peer disconnects; `--continuous` no
  longer needs `--duration`.
- Rust sessions: both sides judge an ending the same way; a stop by the operator
  is a success, a lost or silent peer is a failure, and cleanup or recording
  problems are warnings.
- Rust CLI: `--continuous --duration` fails when no media was sent or received.
- Rust sessions with a duration end when the peer stays silent or a stream never
  delivers.
- Rust listener: rejections name both values, and a listener without a frame
  limit keeps waiting after one.
- Rust recording: slow video no longer causes audio to be dropped, and missing
  audio blocks are written as silence so local and remote files stay in step.
- Rust recording: each side's frames have a `frames.csv` with their times.
- Rust recording: failures and drops are shown while the session runs and added
  to the result as `recording`.
- Rust GUI: closing the window waits long enough for recordings to be finalized.
- Rust CLI: `convert` and `wavsplit` replace existing files only with
  `--overwrite`; `convert` reports a missing or empty input and no longer lists
  TIFF, which it could not read.
- Rust CLI: `wavsplit` reads WAV files with an extensible header and no longer
  holds the whole file in memory.
- Rust video: auto-Bayer no longer swaps red and blue on half of the green
  pixels, and demosaics at capture size before scaling.
- XIMEA: RGB24 is sent and shown in the right channel order.
- XIMEA: the frame-rate timing mode is used, with a warning and a fallback when
  the camera refuses it. A late image no longer ends the session.
- XIMEA: padded image rows are accepted, and `bp_size` is no longer required.
- XIMEA: a listening station applies the same colour settings as a calling one.
- XIMEA colour files need only the three channel gains; the others are not
  applied.
- The reference-peer gate rejects unknown connectors and checks for UltraGrid.
- The proof-bundle check accepts device UIDs with colons and one full-duplex device.
- Release hygiene fails when its `.gitignore` policy list is missing.
- `build_and_run.sh --telemetry` also shows messages without a subsystem.
- The source candidate includes the known-issues list.
- Connector receive: LoLa receive roles now require `--peer` and refuse to start
  without it, so other hosts on the network cannot inject audio or video.
  Datagrams from other sources are counted in the report.
- macOS network receive: oversize datagrams are dropped and counted instead of
  being truncated and accepted. Empty datagrams, EINTR and send-queue pressure
  (ENOBUFS) no longer end a LoLa handshake or session. LoLa audio datagrams
  follow one rule everywhere: a single 1066-byte fragment.
- macOS recording: channels are mapped correctly on devices that deliver
  several buffers. A device whose sample rate differs from `--sample-rate` is
  rejected. SIGINT or SIGTERM ends a take early and writes it as `partial`.
  Takes that would not fit the 4 GiB in-memory budget are rejected up front,
  and video keeps every frame of the take instead of the last 120.
- External connectors: a process group is killed before its output is read, so
  a background child cannot hang the run. Executable probes time out after 5 s.
  Spawned processes get `/dev/null` as input and inherit no other descriptors.
  The auxiliary video `uv` is checked to be UltraGrid before the session starts.
- Rust recording: a session drains its whole recording queue at shutdown.
  WAV headers are updated about once a second and synced at the end. Audio has
  its own queue quota, so video encodes cannot crowd it out. One bad video
  frame no longer stops video recording. Audio continues in `_02`, `_03`
  segments past the 4 GiB WAV limit. `mode` and `video_format` are trimmed
  the same way everywhere.
- Rust network: transient send errors on control and Npcap paths count as lost
  datagrams instead of ending the session. Npcap rejects empty payloads like
  UDP does. Reorder counts reset after a sender restart. MAC addresses must be
  plain hex with one separator kind.
- Rust CLI: `convert` rejects an unknown `--bayer` pattern and a quality outside
  1–100 (exit 2); JPEG quality 1–100 is used as given.
- Tools: the PMR proof-bundle check prints `VERDICT: PARTIAL` when sanitizer
  runs were blocked. Path arguments are resolved from the caller's directory.
  `make` keeps uv's environment outside the checkout, and CI checks the
  actionlint download against its published SHA-256.

- Core Audio: each IOProc registration owns its own callback storage. A failed
  stop, unregister, or callback drain can no longer leave callbacks pointing at
  a freed graph or scratch buffers. Startup failures keep their registration
  handles so cleanup can retry, and stopped output callbacks emit silence. If
  the HAL still refuses teardown when the graph is released, the callback
  storage is kept for the life of the process.
- Rust A/V timing: received audio is re-blocked to the local device's sample
  quantum, combining or splitting peer packets without changing the playback
  rate. Invalid PCM no longer advances sequence state, and duplicate bursts no
  longer trigger a false sender restart. The PortAudio ring keeps producer and
  consumer ownership separate even at capacity one.
- Rust video: invalid frames no longer advance receive freshness; JPEG recording
  gets decoded pixels; network video counters count completed frames, not UDP
  fragments.
- macOS scheduling: media waits wake on control messages. Video transmit and
  receive bursts yield between packets after a quarter of an audio period
  (at most 250 µs). Synthetic capture follows the negotiated audio cadence.
  Transport jitter works across hosts with different uptimes and starts at the
  second observation. Decoded media drains consume and count empty datagrams
  instead of stopping early; the shared and raw receive APIs keep their
  existing empty-payload behavior.
- macOS LoLa lifecycle: a peer disconnect reaches TX, RX, and TX-RX media
  workers, including capture waits and fragment bursts. Outgoing sessions keep
  a control socket for retries and disconnects, and retries stay pinned to the
  accepted session. Bidirectional cleanup joins workers before stopping their
  shared audio bridge. Video settings must match in both directions; audio-only
  negotiation accepts legacy video placeholders.
- macOS media: small downsampling chunks and large mach timestamps no longer
  overflow or trap; rejected playout blocks no longer reserve future playback
  time. Adaptive buffering uses a bounded jitter p99 instead of a smoothed mean.
  Matching interleaved audio layouts use a bounds-checked block copy. Video
  rendering keeps the latest frame per stream, rejects stale sequences,
  re-checks deadlines at delivery against local receive time, and keeps
  continuity across queued frames. Raw preview rejects invalid dimensions.
- Test sources are no longer published. The Swift and Rust integration test
  trees stay local, `Package.swift` declares a test target only if its source
  directory exists, and `make swift-test` falls back to a build when it does
  not. Removed obsolete duplication-baseline entries without raising the
  duplication budget. Hardware latency and reference-peer behavior still need
  separate testing.
- Rust station scheduling:
  - The interleaved loop sends up to 16 video fragments per quantum and stops
    150 µs before the audio deadline. Previously it sent one fragment per pass,
    with a control-socket poll and two blocking-mode toggles on every pass.
  - The control socket is serviced at most every 2 ms unless audio is due.
  - The idle sleep ends 200 µs early and spins to the deadline.
  - The media thread requests elevated priority (Windows `TIME_CRITICAL`, Linux
    `SCHED_FIFO` with a nice fallback, macOS user-interactive QoS) and reports
    the outcome as `realtime_priority`.
  - A ready PortAudio capture block paces the audio deadline ahead of the wall
    clock (`audio_device_paced_services`). A capture backlog above two blocks
    is trimmed to one (`audio_capture_backlog_drops`). A capture wait that
    expires skips the block instead of ending the session
    (`audio_capture_timeouts`).
  - The PortAudio callback ring never spins, and never discards more than one
    block, when the session thread holds a slot.
- Rust station resilience:
  - Transient socket faults (`ENOBUFS`, unreachable host or network, refused or
    reset connection, `EINTR`, and the Winsock equivalents) are counted as
    drops (`audio_send_drops`, `transient_receive_errors`) instead of failing
    the session. Only a fault that lasts two seconds without one successful
    send ends the session.
  - A rejected wrong-peer or wrong-port datagram no longer ends an audio or
    video receive drain early.
  - The audio receive queue resynchronises after 16 consecutive stale
    sequences (`audio_sequence_resyncs`).
  - The video reassembler evicts incomplete frames that are serial-older than a
    newer frame, instead of refusing new frames once 32 incomplete ones pile up.
    Under moderate loss, video used to freeze for up to 2 s
    (`video_superseded_incomplete_frames`).
  - Received video is sequence-gated (`video_out_of_order_drops`).
- Rust station video and UI: JPEG decoding of received frames moved off the
  session thread to a newest-wins decode worker (an inline 720p decode took
  several audio periods). Local capture and received video go to separate
  preview slots. The GUI shows "Received (RX)" when peer video is present and
  labels local capture as not received video. The preview keeps its aspect
  ratio, the idle placeholder is drawn once, and both previews clear when a
  session ends instead of showing the last frame as live.
- Interop corpus: a Rust compatibility test (source not published) replays all
  25 manifest cases and all 110 migration-oracle observations against the Rust
  codec.
- macOS LoLa connector interop with the Rust station:
  - The initiator treats the peer's `/MESG_REJECT` as a final answer and reports
    its reason (`peer rejected QUICKCONN: …`) instead of re-sending `QUICKCONN`
    until the deadline.
  - Audio-only sessions advertise the corpus placeholder video fields
    (`FPS:25;BPP:8;X:640;Y:480;COMP:0;BAYER:0`) instead of zeros, which the
    Rust responder rejected.
  - `SEND_AUDIO_SIGNAL` and `STOP_AUDIO_SIGNAL` end with a trailing `;` like
    every other message without fields.
  - Responder REJECT reasons are short (`audio settings mismatch`,
    `invalid media settings`).
  - A validated `/MESG_DISCONNECT` from the pinned peer's address and control
    port ends the live RX media loop within 50 ms and is recorded in the report.
  - The responder's final `STOP_AUDIO_SIGNAL` and `DISCONNECT` carry the
    negotiated SID.
- macOS direct-peer runtime:
  - The A/V session runs on a dedicated user-interactive thread. With preview
    on, the main thread pumps the run loop so the AppKit preview window
    renders; from the CLI it never did.
  - The newest-frame video workers always publish a finished result. Under load
    every result used to be superseded and no frame was delivered.
  - A failed video encode drops the frame instead of ending the session.
  - `ENOBUFS` is treated as backpressure; unreachable, refused, and interrupted
    sends are counted drops instead of session failures. Receive treats
    refused, reset, interrupted, and zero-length datagrams as "no datagram".
  - Removed the redundant `MSG_PEEK` before every receive and the discarded
    second audio-engine run per PCM packet.
  - The control-socket poll reuses one 16 KiB buffer, reads at most 64
    datagrams, and counts undecodable ones.
  - Video reassembly updates its bucket in place instead of copying the
    fragment table for each fragment.
  - Playout re-anchors only when a payload is later than the target buffer, and
    trims sustained excess latency (`audioPlayoutReanchors`).
  - The adaptive RX controller uses RFC 3550 interarrival jitter instead of
    comparing two hosts' clocks.
  - Capture blocks are stamped with the input sample time.
- Rust station media plane:
  - Every readable audio datagram enters the bounded receive queue, and exactly
    one block is played per audio deadline, so clustered arrivals are absorbed
    instead of dropped. The transport no longer discards older audio blocks.
  - The audio queue defaults to depth 4 with prefill 0 (settings, session
    profiles, and tabs) and gives back latency it borrowed after a late burst.
  - Remote audio is re-blocked to the local device block size when a peer uses
    a different frames-per-packet, instead of failing the session.
  - A full playout ring drops the oldest block as a counted drop instead of
    ending the session.
  - Video receive drains a bounded burst per scheduler quantum. It used to read
    one datagram, which capped throughput near 1,000 datagrams per second.
  - A video frame blocked by socket backpressure is retried for up to one frame
    interval instead of being dropped on the first `EWOULDBLOCK`.
  - Media sockets request larger kernel buffers, falling back to smaller sizes.
- Rust station control plane:
  - Unanswered `CHECKLOLASTATUS` and `QUICKCONN` datagrams are re-sent every
    500 ms until the negotiation deadline, and nothing is sent after it.
  - While waiting for `QUICKCONN`, the responder answers every repeated status
    check. If the initiator repeats `QUICKCONN` during media, the responder
    re-sends its cached `QUICKCONN_ACK` (at most once per 100 ms), so a lost
    acknowledgement no longer strands the session.
  - A `QUICKCONN` with unusable media fields gets a `/MESG_REJECT`
    (`invalid media settings: …`) instead of ending the listener. Audio-only
    sessions accept zeroed video fields.
  - REJECT reasons and chat text are shown with their TXT escapes decoded.
  - A persistent (GUI) listener waits for its peer until the operator stops it,
    instead of timing out after the session timeout.
- macOS LoLa connector:
  - Live RX and TX-RX sessions receive until the session deadline and keep a
    bounded evidence sample. They used to stop, with growing memory, at an
    expected datagram count.
  - The live RX window is the session duration instead of a fixed second.
  - A malformed playout payload is counted instead of ending the receive loop.
  - Audio datagrams carry any whole number of 16-bit frames that fits the
    padded 1066-byte datagram, so 32- and 64-frame peers interoperate.
  - Live frame validation reports incomplete video frames and orphan fragments
    instead of failing the report.
  - Unanswered status and quick-connect requests are re-sent every 500 ms.
  - Live receive puts every clustered audio block into a four-block playout
    ring instead of keeping only the newest.
- macOS direct-peer AV loop: video fragments leave in bounded bursts (16 per
  turn, more when the next frame is far off) instead of one per audio poll. The
  loop returns at once while fragments remain. Backpressured frames are retried
  for up to a frame interval before being dropped, and a refused fragment is
  re-sent, not skipped. The video socket requests a 2 MiB kernel buffer,
  falling back to smaller sizes.
- Redesigned the static `web/demo` walkthrough ("Patch sheet"): token-based
  styles matching the native porcelain, graphite, and yellow-marker palette,
  pencil-versus-ink styling for evidence, a phone index strip instead of a
  drawer, and new tour images.
- Moved the external connector families, show-control bridges, and the managed
  process runner from `OpenLolaApplication` into a new `OpenLolaIntegrations`
  SwiftPM target. `OpenLolaCore` re-exports it, so the public products are
  unchanged.
- Renamed macOS source folders to match their targets (`OpenLolaAppSupport`,
  `open-lola-app`, `AppShell`, `IntegratedAV`, `Evidence/Certification`).
- `station::profile` now owns Rust `.ssn` session files, removing the `config`
  and `station` module cycle. The `.ssn` format is unchanged and now covered by
  a characterization test.
- The E2E benchmark PASS gate accepts the current
  `docs/benchmark-methodology.md` reference as well as the retired
  `benchmark-e2e-av.md` name.
- Split the repository into macOS, Rust station, and Linux compatibility
  runtimes.
- Reorganized the Swift code into application, session, media, transport,
  integration, evidence, and platform modules. Public SwiftPM products, CLI,
  and report formats are unchanged.
- Moved vendored codecs to `third_party`, shared protocol fixtures to
  `interop/lola2`, development tooling to `tools`, and the static demo to
  `web/demo`.
- Split the catch-all Python connector modules into lifecycle, receive, and
  support modules, and removed the obsolete root compatibility wrappers.
- Removed internal catalogs (source ownership, commands, routes, runtime paths,
  report schemas, goal closure, evidence tasks) from the production CLI.
- Added Swift behavioral tests, a root Cargo workspace, CI jobs for both
  runtimes, and automated architecture checks.

### Proposed `v0.1.0-alpha.1` source alpha

#### Added

- Open LoLa signal-path identity: adaptive SVG marks, reproducible
  social-preview and macOS icon assets, and a compact native Signal Desk
  signature.
- Contribution, security, conduct, issue, and pull request guidelines, and a
  support policy for the source alpha.
- A public status snapshot, a source-only release procedure, and reproducible
  light and dark renders of the real SwiftUI views for the documentation.
- A deterministic check that every first-party Swift, Python, shell,
  PowerShell, C, C-header, and Dockerfile source, and every public API and
  command entry point, is documented.

#### Changed

- Standardized the name Open LoLa, renamed the unpublished Python distribution
  to `open-lola-linux-connector`, and documented how Open LoLa relates to and
  credits LoLa.
- Defined which documents are public and what a release candidate contains.
- Reworked the native Signal Desk around configuration, measured results, and a
  persistent guarded transport.
- Candidate export now rejects unapproved screenshots and Opus C sources not
  selected by `Package.swift`, and refuses a dirty checkout unless an
  inspection-only override is set. Changes that touch only forbidden paths now
  run CI.
- The tracked-file check fails when run outside Git, the minimum-version CI job
  really runs Python 3.11, and third-party checkout steps are pinned by commit.
- Documented that control and media traffic is unauthenticated, the trust model
  for process adapters, and the limits of the UltraGrid passphrase.
- The Linux synthetic self-test uses paired localhost ports instead of needing
  a `127.0.0.2` loopback alias, which not every system has.
- Direct-peer audio and video stop with a bounded `mediaPause` exchange before
  the connected UDP transports close, and the control loop tells a peer pause
  apart from a fatal shutdown.
- Refreshed the README, platform matrix, Linux onboarding, testing notes,
  release manifest, third-party inventory, and current-state documentation.
- Replaced low-value source comments with short notes on responsibilities,
  invariants, fallbacks, protocol details, and evidence limits.

#### Release status

- The product and release verdict stays `PARTIAL`.
- Source-candidate Opus content is limited to the selected C files, headers,
  and the four required upstream notice files.

This prepares for collaboration on the source alpha. `v0.1.0-alpha.1` has not
been tagged, pushed, published, supported, or validated for field use.
