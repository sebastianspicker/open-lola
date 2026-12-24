<div align="center">

<h1>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/assets/open-lola-wordmark-dark.svg">
  <img src=".github/assets/open-lola-wordmark-light.svg" alt="Open LoLa" width="320">
</picture>
</h1>

**An independent, experimental project for configuring, running, and measuring low-latency audio and video sessions.**

[![tests](https://github.com/sebastianspicker/open-lola/actions/workflows/tests.yml/badge.svg)](https://github.com/sebastianspicker/open-lola/actions/workflows/tests.yml)
[![release readiness](https://github.com/sebastianspicker/open-lola/actions/workflows/release-readiness.yml/badge.svg)](https://github.com/sebastianspicker/open-lola/actions/workflows/release-readiness.yml)
![status](https://img.shields.io/badge/status-source%20alpha%20%C2%B7%20PARTIAL-orange)
![platforms](https://img.shields.io/badge/platforms-macOS%20%C2%B7%20Windows%20%C2%B7%20Linux-lightgrey)
[![license](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)

</div>

Open LoLa has two runtimes: a native **macOS app and CLI**, and a **Rust station**
for Windows and Linux. They share protocol test fixtures but no runtime code.
Python is used only for repository tooling.

> _Claude was used to polish and proof-read the code and documentation of this repository._

<details>
<summary>Status and limitations</summary>

> [!NOTE]
> Open LoLa is an independent experimental project for low-latency audio and video sessions.
> Developed independently alongside my main professional work. The runtimes are source-alpha
> software, and the overall verdict remains PARTIAL. They provide a research and development
> foundation for session setup, measurement and validation, rather than a ready-to-use
> conferencing product.
>
> **Disclaimer.** Local builds, loopback checks and synthetic reports do not establish physical
> latency, device compatibility or reference-peer interoperability. Validate the actual devices,
> network, media path and session requirements before relying on it. You are responsible for
> deployment and for interpreting the resulting measurements.

</details>

A typical evaluation follows this sequence; hardware and peer compatibility
still need validation for the selected route.

```mermaid
flowchart LR
    Runtime["Choose macOS or Rust runtime"] --> Setup["Configure devices and route"]
    Setup --> Session["Run a matched peer session"]
    Session --> Evidence["Review measurements and reports"]
```

> Open LoLa is not affiliated with or endorsed by the LoLa project,
> Conservatorio di Musica Giuseppe Tartini, or GARR.

## Screenshot tour

The macOS app shows what is set, what is running and what was measured in
separate places, so a rehearsal on one Mac is not confused with a measurement
between two.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/assets/open-lola-signal-desk-dark.png">
  <img src=".github/assets/open-lola-signal-desk-light.png" alt="The Open LoLa app on its Check page: both ends of the session in a dark band above, the chosen devices and formats below, and an armed run ready to start. Nothing is measured.">
</picture>

_Offline render of the SwiftUI views with synthetic devices. It is not a live
measurement._

The band at the top shows both ends of the session with the project's mark
between them: one note with two stems, the way printed music writes two players
on the same note. The band is dark while nothing runs and turns yellow while a
session is live. The state is always written out as well.

The column on the left has four steps:

| Step | What it is for |
|---|---|
| **Configure** | Choose how to connect, the devices and the other end |
| **Check** | Read what the next run uses, and what is still missing |
| **Run** | Follow the run; values from its report and a preview of this Mac's camera |
| **Review** | See whether the run finished, and whether its report was validated |

Below them are the tools: Routing, Streams, Packets, Validation and Diagnostics.

The browser demo in [web/demo](web/demo) has its own tabs (Session, Setup,
Monitor, Evidence, Screenshots), which differ from the app. It shows fixture
data, not live hardware:

<p align="center">
  <img width="49%" src="web/demo/assets/tour/demo-session.png" alt="Session page of the demo: the next step, measured values marked Not measured, and six open checks.">
  <img width="49%" src="web/demo/assets/tour/demo-setup.png" alt="Setup page of the demo: address of the other end and made-up devices above a simulated check.">
</p>
<p align="center">
  <img width="49%" src="web/demo/assets/tour/demo-monitor.png" alt="Monitor page of the demo: connection and media rows marked Not measured, with sample streams and packets folded away.">
  <img width="49%" src="web/demo/assets/tour/demo-evidence.png" alt="Evidence page of the demo: this rehearsal kept apart from an older sample report.">
</p>

To try it, open [web/demo](web/demo) in any browser (see the quick start for a
local server). It only changes page state: it does not discover devices, use the
network, or run native code.

## Status

Open LoLa is a source alpha, and its overall verdict is `PARTIAL`. Local builds,
tests, loopback runs, synthetic reports, and offline renders do not prove
physical latency, device compatibility, interoperability with a reference peer,
or safety on hostile networks. Nothing is signed, notarized, or distributed.
[Current state](docs/current-state.md) lists what has and has not been shown.

## Components

| Path | Purpose | Technology | How it is used | Documentation |
|---|---|---|---|---|
| `runtimes/macos/` | Operator app, CLI, direct-peer sessions, media adapters, integrations, and reports | SwiftPM, SwiftUI, AppKit, Core Audio, AVFoundation | Built and run on macOS 14 or later | [Architecture](docs/architecture.md) |
| `runtimes/rust-station/` | Windows and Linux LoLa 2.0 station with native and diagnostic backends | Rust, egui, ALSA, V4L2, PortAudio, XIMEA, Npcap | Cargo package and `rusty-lola` executable | [Rust station](runtimes/rust-station/README.md) |
| `interop/lola2/` | Versioned synthetic wire corpus shared by both runtimes | JSON | Read by Rust checks and optional local macOS corpus tests | [Corpus](interop/lola2/README.md) |
| `web/demo/` | Simulated walkthrough of the app | Static HTML, CSS, JavaScript | Served by any static file server | This README |
| `tools/` | Checks, local packaging, release export, and interoperability helpers | Shell, Python, Swift | Run from the repository root | [Tool index](tools/README.md) |
| `third_party/` | Vendored Opus and JPEG XS source | C/C++ and upstream support files | Opus is always built; JPEG XS only in an opt-in build | [Third-party notices](THIRD_PARTY_NOTICES.md) |

[docs/architecture.md](docs/architecture.md) covers the macOS Swift targets,
runtime flows, and which module owns which state.

## Prerequisites

The full repository check runs on macOS and needs:

- Xcode 26.6 with Swift 6.3.3 or newer (CI uses this version; a newer Xcode is
  used when `/Applications/Xcode-26.6.0.app` or `/Applications/Xcode_26.6.app`
  is absent, see below);
- Python 3.14.6 for the pinned development environment (tooling supports 3.11
  and later);
- `uv` 0.10.7 or newer (CI pins 0.10.7);
- Rust 1.99.0 with Cargo, rustfmt, and Clippy (pinned in `rust-toolchain.toml`;
  rustup installs it automatically);
- `shellcheck`.

Testing the station's XIMEA, PortAudio/ASIO, Npcap, and native GUI support
needs Windows. Linux device testing targets Ubuntu 24.04 x86_64; see
[Linux migration and validation](docs/linux-migration.md).

## Quick start

Run all commands from the repository root.

```bash
uv sync --locked --extra dev
make architecture
```

`make` uses `/Applications/Xcode-26.6.0.app` or `/Applications/Xcode_26.6.app`
if present, otherwise the Xcode selected by `xcode-select -p`. Set
`DEVELOPER_DIR` to choose a different one.

Build the macOS package outside the checkout and try the CLI:

```bash
export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
swift build --disable-sandbox \
  --scratch-path /private/tmp/open-lola-swiftpm-build
OPEN_LOLA_CLI="$(swift build --disable-sandbox \
  --scratch-path /private/tmp/open-lola-swiftpm-build \
  --show-bin-path)/open-lola"
"$OPEN_LOLA_CLI" --help
"$OPEN_LOLA_CLI" session-capabilities
```

`--help` lists the session commands first. [Running a session](docs/running-a-session.md)
has recipes for two Macs, a supervised run, and the Rust station. None of them
has been tested on hardware yet.

JPEG XS video compression is not in the default build. The vendored JPEG XS
reference code is licensed for evaluation and testing only and grants no patent
licence, so do not distribute binaries built with it. To include it for local
testing, set `OPEN_LOLA_ENABLE_JPEG_XS=1` when SwiftPM resolves the package, for
example `OPEN_LOLA_ENABLE_JPEG_XS=1 swift build ...`, and use a separate
`--scratch-path`. Without it, `--video-compression jpeg-xs` fails with a message
saying JPEG XS is not built in.

In a graphical macOS session, build and launch a local test app bundle
(ad-hoc signed, not for distribution):

```bash
OPEN_LOLA_APP_DIST_DIR=/private/tmp/open-lola-app-dist \
OPEN_LOLA_SWIFT_BUILD_PATH=/private/tmp/open-lola-swiftpm-build \
  bash tools/macos/build_and_run.sh run
```

Run the Rust station self-test with synthetic media on localhost, and show its
help:

```bash
cargo run -p rusty-lola --no-default-features -- selftest --duration 0.25
cargo run -p rusty-lola -- --help
```

Serve the browser demo:

```bash
python3 -m http.server 4173 --bind 127.0.0.1 --directory web/demo
```

## Configuration

The macOS app stores its settings in `UserDefaults`. The Rust station reads
settings and session files and lets CLI flags override them.
[docs/configuration.md](docs/configuration.md) covers precedence, storage, and
which inputs are trusted.

## Verification

Run the focused checks while you work:

```bash
make architecture
make code-quality
make test-python
make test-rust
make lint
```

Before a change that touches both runtimes or the release export, run:

```bash
make verify
```

`make verify` checks the source only. It always ends with a `PARTIAL` verdict and
does not approve a release. [docs/testing.md](docs/testing.md) lists the exact
commands, what CI covers, and the hardware checks still missing.

## Compatibility and security

Stable interfaces include the SwiftPM product and module names, both CLIs, the
report and settings formats, and the documented wire and corpus behavior. See
[docs/source-contracts.md](docs/source-contracts.md).

Control and media traffic is not authenticated. Use an isolated, trusted network
and executables you have reviewed. Read [SECURITY.md](SECURITY.md) before you run
a listener or use the process, DLL, SSH, or packet-capture integrations.
[ALPHA_KNOWN_ISSUES.md](ALPHA_KNOWN_ISSUES.md) lists what does not work yet.

## Contributing and releases

Read [CONTRIBUTING.md](CONTRIBUTING.md) before you start.
[docs/RELEASING.md](docs/RELEASING.md) explains how a source candidate is
prepared. No command in this repository publishes a release.

First-party source and documentation are licensed under [Apache-2.0](LICENSE).
Vendored components keep their own licenses; see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and [LEGAL.md](LEGAL.md).
