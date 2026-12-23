# rusty-lola

`rusty-lola` is the Windows and native Linux station in the Open LoLa workspace.
It implements LoLa 2.0 independently of the macOS Swift runtime.

- Windows defaults to XIMEA cameras and PortAudio/ASIO audio. Ordinary USB/UVC
  webcams work through the Media Foundation camera backend.
- Linux defaults to V4L2 and ALSA.
- Media travels over UDP, or over Npcap on Windows.
- Diagnostic (synthetic) media is used only when you select it.

## Requirements

- Stable Rust, edition 2021.
- Windows for XIMEA or Media Foundation cameras, PortAudio/ASIO, and Npcap; or
  Ubuntu 24.04 x86_64 for ALSA and V4L2.
- Locally licensed native libraries and connected devices for the hardware
  paths.

Cross-platform tests use the diagnostic adapters and UDP loopback, so they say
nothing about native drivers or physical hardware. See
[Linux migration](../../docs/linux-migration.md) for device configuration and
the replacement for every retired Python option.

## Windows/Linux checks

The `make` targets in the repository root assume a macOS developer machine
(bash, GNU make, Xcode, `uv`). On Windows and Linux, run plain `cargo` from
`runtimes/rust-station` (the same commands work in PowerShell):

```text
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --all-features -- -D warnings -D clippy::undocumented_unsafe_blocks -D clippy::missing_safety_doc
cargo test --workspace --all-targets --all-features
cargo test --workspace --all-targets --no-default-features
cargo run --no-default-features -- selftest
```

On Windows, first install Visual Studio Build Tools with the "Desktop
development with C++" workload, then run `rustup default stable` (the
`x86_64-pc-windows-msvc` host). On Linux, install a C toolchain and, for the
native paths, `libasound2` and the V4L2 headers and utilities (`v4l-utils`).

## Build and test

From this directory:

```bash
cargo test
cargo build --release
```

From the repository root, run the full Rust checks:

```bash
make test-rust
```

The corpus compatibility test (its source is not published) replays every case
of `../../interop/lola2/manifest.json` and the 110 ASCII/OSC15 observations of
`migration-control-oracle.json` against the public `rusty_lola::protocol` API.
The manifest cases cover control and media encode/parse, reject categories, and
1024-byte NUL padding. The corpus is synthetic regression data, not a capture
from Windows.

The default `gui` feature includes the interactive egui application. For a
CLI-only build without `eframe`:

```bash
cargo build --release --no-default-features
cargo run --no-default-features -- ui --headless
```

This build keeps the `ui` command and the headless controller. Interactive `ui`
needs `--features gui` or the default features. `ui --settings`,
`--camera-backend` and `--audio-backend` apply to both; `--timeout` and
`--frames` are for the headless controller only and are refused without it.
Command names, settings, and media defaults are the same in both builds.

### The station window

`ui` starts from the defaults or from `--settings <file>`, which must exist. A
backend flag replaces only the backend it names; a picture size from a file is
kept. What the fields show is what the next session uses, and any change asks
for Ready and Arm again. An empty recording path means `record_out` in the
working directory; while a session records, the window shows the folder.

The Setup page loads and saves the file named in its "settings file" field.
A file that does not pass the settings checks changes nothing. Saving over an
existing file that this window has neither loaded nor saved takes a second
click on "Replace file". Peer role, stream toggles and test signals are not
settings and are not saved.

The header shows LIVE only while media streams. Why a session failed stays in
the header until the next start, and its warnings go to the log. A chat typed
without a session is sent at the next start; only the latest one is kept. Chat
is ASCII, as on the wire. The two tabs each keep an address and a session ID.

## Run

For a LAN session, run `listen` on one host and `connect` on the other. Without
`--frames`, `--duration` or `--continuous`, the session runs until Ctrl-C or
until the peer sends DISCONNECT, and `listen` waits for its peer without a time
limit. `--frames N` ends after N frames in each direction and `--duration` after
that many seconds. `--continuous --duration` stops at that time and fails if no
media was sent or received by then:

```bash
cargo run -- listen --remote-ip 192.0.2.10
cargo run -- connect 192.0.2.20 --duration 30
```

`station` is a loopback demo. It talks to a synthetic peer on the same host,
caps the stream at 160x120, and prints a notice saying so. Its `--timeout`
bounds negotiation only. `emulate` and `tester` run synthetic emulation modes,
and the `diagnostic` backend (settings alias `software`) produces synthetic
media. Each prints a notice on stderr.

```bash
cargo run -- identity
cargo run -- station --timeout 5 --frames 3 --no-extras \
  --camera-backend diagnostic --audio-backend diagnostic
cargo run -- ui --headless --run-connect --frames 2
```

`cargo run -- --help` and each subcommand's `--help` list the current
arguments. The commands are `identity`, `station`, `connect`, `listen`,
`emulate`, `tester`, `convert`, `wavsplit`, `ui`, `check-remote`,
`session-profile`, `multi-sid`, `status`, `selftest`, `devices`, and
`decode-pcap`.

`status <peer>` asks a LoLa station for its status, repeating the request every
500 ms until `--timeout`; it takes `--control-dialect`, and `--local-ip` if the
route to the peer is not the one to use. `check-remote <host>` reports a host as
reachable only on a ping echo reply or an answer to a TCP connect; a time that
was not measured is left empty.

### `connect` and `listen`

`connect <remote-ip>` is the initiator and `listen` the fixed-port responder.
Both accept a bounded duration, separate RX and TX stream directions, settings
and session files, and native or diagnostic backends. Default ports are 7000
(control), 19788 (audio), and 19798 (video).

`listen --remote-ip <ip>` names the expected LAN peer; `connect` takes it as a
positional argument. If `--local-ip` is unset and the remote is not loopback,
the station picks the local IP from the OS route to the remote and prints it on
stderr; pass `--local-ip` to override. Listeners ignore datagrams from any other
IP and name the last unexpected sender when they time out.

Other options:

- `--extras` asks the peer for bounce-back, its audio test signal and a test chat
  and switches bounce-back off again at the end; it is meant for interoperability
  tests. By default, and with `--no-extras`, nothing of that is sent. The GUI
  sends these requests in its loopback mode only; a chat you type is always sent.
- `--record <dir>` records the session's audio and video (or set
  `recording.enabled` in `--settings`). Each session gets its own folder.
  Missing audio blocks are written as silence, so the local and remote WAV files
  stay in step, and `frames.csv` beside the frames of each side lists their
  times. Failures and dropped media show in the progress line, the GUI status
  line and the `recording` field of the result.
- `--report <path>` also writes the result JSON atomically.
- With a XIMEA camera the picture comes from a camera catalog mode.
  `--camera-mode-id <id>` selects one and combines with `--fps` only. `--width`,
  `--height` and `--bpp` instead pick the mode of the configured camera that has
  them and otherwise keeps the configured mode's values; if there is none, the
  command fails and lists that camera's modes. `--fps` is the rate to run at,
  from 1 to the mode's maximum; without it the saved `video.fps` applies, lowered
  to that maximum with a notice. A mode named by a `--session` profile brings its
  size along like the flag; one from the settings file is scaled to the saved
  `video.width` and `video.height`.
- `--test-signal-mode send` or `both` replaces the outgoing audio and video with
  the test signal; `receive` changes nothing on this side.
- `--continuous`, and a session without a limit, prints a progress line about
  every 5 seconds.
- A session without a frame limit, or with `--duration`, fails when nothing
  arrives from the peer for `network.peer_silence_timeout_secs` (default 5; 0
  turns this off). Sessions that receive no media are not watched. It also fails
  when the peer leaves before any of its media arrived.

Failures print `connect failed: ...` or `listen failed: ...` on stderr, and
every failed result has a non-empty `error`. A finite run is `ok` when every
enabled direction reached its frame count, also when the peer leaves first;
otherwise the error says what fell short. Cleanup and recording problems do not fail a run: they are printed and
listed in `cleanup_warnings`. A listener that waits without a frame limit
answers a mismatched request with a rejection, keeps it in `reject_text` and
goes on waiting.

### `convert` and `wavsplit`

Neither replaces an existing file unless `--overwrite` is given. `convert` reads
BMP, PNG and JPEG (`bmp2jpeg` reads BMP and PNG only). `wavsplit` reads PCM WAV,
including the extensible header, and never writes over its input.

### Settings limits

`connect`, `listen` and `station` use the saved settings that a flag does not
replace; `--audio-only` adds to `video.audio_only` and cannot switch it off.
`video.fps` is at most 240, `video.width` and `video.height` at most 8192, and
`video.bpp` is 8 or 24 (a saved 16 or 32 is read as 8 or 24, with a notice).
An incomplete picture is never shown; `video.incomplete_frame_threshold_pct` in an
older settings file is ignored.
`--duration` is at most 86400 seconds. With ALSA, `audio.input_offset` must be 0,
and `audio.local_audio_loop` has no effect.

### Stopping a run

Ctrl-C (SIGINT) or SIGTERM stops a `connect`, `listen` or `station` run cleanly. The
session sends DISCONNECT and still prints the result JSON with `ok: true`
(also while `listen` is still waiting), `stopped_by`, and a "stopped by
operator" note. The exit status is 130 for SIGINT and 143 for SIGTERM (130 for
Windows console events). A run that had already failed keeps its failure and
exits 1. A second signal exits immediately. Closing the GUI window stops a live
session the same way, waiting up to 21 seconds for the disconnect and for
recordings to be finalized, and prints a warning if that was not enough.

Closing the Windows console window, logging off and shutting down stop a run in
the same way, but Windows ends the process after about five seconds. The program
waits up to 4 s for the run to end; a long recording may not be finalized in that
time. Stop with Ctrl-C first when the files matter.

When the peer ends the session with DISCONNECT after some media, that is a
normal end too: `ok: true`, a "the peer ended the session" note, and exit status
0. A DISCONNECT before any media is a failure.

## Configuration

Values apply in this order: defaults, `--settings`, `--session`, then CLI
flags. `station --settings <missing-path>` creates a default file; `connect`
and `listen` reject a missing settings file.

JSON session profiles use the Open LoLa format. `.ssn` input accepts tagged Open
LoLa JSON or the documented subset of Windows LastSsn INI fields.
`session-profile --out name.ssn` writes tagged Open LoLa JSON; it never writes a
proprietary Windows session file.

### Receive queues

- `network.audio_receive_queue_depth` (default 4) bounds how many audio blocks,
  sized to the local device, the receiver may hold. Peer packets are combined
  or split into one local block per audio deadline, so peers with different
  packet sizes keep the sample rate. When a peer's packet interval is longer
  than the configured depth, the queue still holds at least one whole peer
  packet.
- `network.audio_receive_prefill` (default 0) holds back playout until that
  many blocks are queued. If the queue stays above its prefill target for about
  0.7 s, it discards one block and reports a realigned buffer.
- `network.video_receive_queue_depth` defaults to 1 (newest frame only).

### Network monitor

`network_monitor` in the result JSON holds these values:

- `jitter_ms`: arrival jitter against the nominal block or frame period, as in
  RFC 3550. It is the audio value when audio is received, else the video value.
- `drops`: `lost` (never arrived) plus `late` (arrived after a newer packet and
  was not used). Each packet counts once.
- `send_failures`: audio blocks this side could not send.
- `local_discards`: received media this side discarded, because it was unusable
  or displaced from a full queue.
- `video_fps` and `audio_fps`: rates received over the last 2 s, 0 when nothing
  arrives. `video_sent_fps` and `audio_sent_fps` are the rates sent.

A receive fault that is expected to pass, such as a network adapter resetting,
is counted in `transient_receive_errors`. The session fails when such faults last
for 2 s without a successful receive, as for sending.

A native camera that delivers faster than the configured frame rate has the
extra frames dropped. V4L2 and XIMEA capture use the newest frame the camera has
ready; Media Foundation skips held samples older than a frame period. A camera
that delivers no frame for 3 s ends the session with a video backend error.

Audio captured while the camera opens is discarded before streaming starts.

### Npcap

`RUSTY_LOLA_LOCAL_MAC` and `RUSTY_LOLA_PEER_MAC` set MAC addresses for
controlled Npcap diagnostics when automatic resolution does not work. Use
ordinary UDP for routed peers.

Npcap sends each packet as one Ethernet frame, so `network.video_packet_size`
(`--packet-size`) is at most 1472 there; UDP accepts up to 8192.

A stream this side does not receive, for example with `--audio-only` or
`--rx-audio`, is left out of the capture filter.

Npcap receive counters count accepted and rejected packets as they are read.
Kernel drop statistics are refreshed only for the final session report and once
more before capture closes; receive polls and ordinary status copies use the
cached values. If a refresh fails, the session reports the error as usual, the
partial report keeps all transport fields and the last software counters, and
capture still closes.

See the repository [configuration reference](../../docs/configuration.md) for
precedence and trust details.

## Layout

| Path | Responsibility |
|---|---|
| `src/protocol/` | LoLa control and media framing |
| `src/config/` | Settings, session import, catalogs, and bundled resources |
| `src/net/` | Fixed-port UDP, Npcap, and reachability |
| `src/audio/`, `src/video/` | Native and diagnostic media adapters |
| `src/station/` | Session lifecycle, monitor, recording, emulation, and multi-SID behavior |
| `src/ui/` | egui and headless UI controller |
| `data/camera_modes/` | Tracked camera-mode resources |

## Windows native libraries

The station loads vendor DLLs (xiAPI, PortAudio, wpcap/Packet) only by absolute
path, from these locations in this order:

1. `C:\Windows\System32` (and `C:\Windows\System32\Npcap` for Npcap);
2. the vendor directory: `C:\Program Files\XIMEA\API\xiAPI` or
   `C:\Program Files\Open LoLa\portaudio`;
3. the directory of the running executable, as a fallback when no installed
   library exists. Only the known file names are accepted there
   (`xiapi64.dll`/`xiapi.dll`/`xiapi32.dll`,
   `portaudio_x64.dll`/`portaudio.dll`/`portaudio_x86.dll`,
   `wpcap.dll`/`Packet.dll`), and an executable directory on a UNC or network
   path is refused.

Nothing else is searched: not `PATH` or the working directory. This list
applies to the top-level DLL only. Its imports resolve from that DLL's
directory (`LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR`) and System32. Media Foundation
DLLs load from System32 only.

The loader does not check signatures or digests, so keep the installation
directories under your control and use only licensed libraries from known
sources. See the repository [security policy](../../SECURITY.md).

## Windows audio (PortAudio/ASIO)

The audio backend accepts only ASIO devices. It looks for `portaudio_x64.dll`,
`portaudio.dll`, or `portaudio_x86.dll` (in that order) in the locations above.
Install a PortAudio build with the ASIO host API enabled next to
`rusty-lola.exe` or into `C:\Program Files\Open LoLa\portaudio`.

With no `input_device`/`output_device` configured, the station uses the ASIO
host API's default devices; if no ASIO driver is installed, the error says so.
`rusty-lola devices` lists every PortAudio device under `portaudio.devices`
with its index, name, host API, channel counts and default sample rate, and
marks ASIO devices with `"asio": true`. Pass one of those names to
`--input-device` / `--output-device` (or the settings keys) to choose a device.

The stream asks for one buffer (`audio.buffer_samples`) of latency in each
direction; the driver may require more. The result JSON reports what it granted
as `audio_input_latency_ms` and `audio_output_latency_ms`, when the PortAudio
library can tell. The internal rings hold that latency plus four buffers, 8 to
64 buffers. Captured blocks that wait beyond the granted input latency plus one
buffer are dropped and counted in `audio_capture_backlog_drops`.

"Refresh devices" in the GUI initialises PortAudio again, so an interface
switched on later appears. While a session streams, the old list stays. A failed
load or initialisation is tried again on refresh and on the next connect.

## Windows video (XIMEA or Media Foundation)

XIMEA sessions apply the channel gains `m_RedGain`, `m_GreenGain`, and
`m_BlueGain` from `XimeaColors.ini`. The other LoLa colour keys (`m_GainAll`,
`m_Luminosity`, `m_Chromaticity`, `m_BadPixelsCorrection`,
`m_RawColorCorrection`) are optional and are not applied.

`--camera-backend mediafoundation` (alias `mf`, settings
`video.backend: "mediafoundation"`) captures from any camera Media Foundation
lists as a video capture device, which covers ordinary USB/UVC webcams. XIMEA
stays the Windows default so existing XIMEA stations and their camera-mode
catalogs behave as before; select Media Foundation by name.

- `video.device` selects a camera by friendly name or symbolic link. When it is
  empty, `video.local_camera_index` picks the n-th camera.
- `video.width` and `video.height` must match a mode the camera offers
  exactly. A native rate within 0.5 % of `video.fps` matches, the nearest first,
  so 30000/1001 serves 30; the result JSON gives the rate used as
  `camera_frame_rate`. A frame-rate range that contains the requested rate also
  matches. There is no scaling or automatic negotiation. A mismatch fails with
  the list of offered modes.
- The camera's NV12, YUY2, or RGB32 output is converted to the session format:
  `video.bpp` 8 gives Mono8 (luma) and 24 gives RGB24. Mono8 requires
  `video.bayer` 0, because webcam luma is not a Bayer mosaic.
  `video.pixel_format` may name `NV12`, `YUY2`, or `RGB32` to force one; empty
  picks the cheapest. MJPEG-only modes are listed but not used.
- `rusty-lola devices` lists each camera under `mediafoundation.devices` with
  its native modes. A camera whose name cannot be read is still listed, with an
  `error` field giving the reason; a camera that cannot be opened has a
  `modes_error` field. The GUI shows an unreadable camera with its reason and
  does not let you choose it.

Media Foundation DLLs (`mfplat.dll`, `mf.dll`, `mfreadwrite.dll`, `ole32.dll`)
load at runtime from `C:\Windows\System32`. Windows N editions need the Media
Feature Pack. On other systems the backend reports that it is unsupported.

## Network security

LoLa-compatible traffic is neither authenticated nor encrypted. Source and port
filtering reduces accidental cross-talk but does not identify the peer. Run on a
trusted isolated network or a separately secured tunnel.

## License

The crate is Apache-2.0, like the rest of Open LoLa; see `LICENSE-APACHE`.
