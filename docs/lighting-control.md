# Lighting and control

In code today: the macOS runtime parses and sends OSC cues over UDP, reports
their timing and audio impact, and has a lighting safety gate that decides
whether Art-Net or sACN output would be allowed. It does not send Art-Net or sACN
packets, and no fixture, bridge, or external peer has been tested.

Lighting and show control may follow audio timing but never run blocking or
unbounded work on the audio callback.

## Evidence Labels

| Control area | Label |
|---|---|
| OSC, MIDI, Art-Net, sACN, and DMX terminology | `public standard` |
| Cue reports, arming state, allowlists, and failure policy | `original open-lola design` |
| Fixture timing and audio-impact thresholds | `experimentally derived requirement` |

## What the code does

- OSC message parsing and UDP loopback runs, with one-way delay summaries (the
  report fields are named `jitter`). `osc-cue-external-run` also sends to
  loopback only: what it records about an external peer is your statement, and
  nothing is sent to that peer. No audio impact is measured;
- lighting safety and report models for Art-Net and sACN fixture workflows.
  `lighting-gate-run` only takes the gate decision: nothing is sent, captured, or
  measured. The destination must be an IPv4 address that fits the network mode,
  sACN universes are 1 to 63999, and Art-Net universes 0 to 32767;
- a read-only ATEM TCP probe (see [Blackmagic and ATEM video](video-blackmagic-atem.md)).

## Safety rules for live output

Before any live output you need:

- arming by the operator;
- an isolated or approved network;
- an allowlist of destinations and universes;
- a named owner for each fixture or bridge;
- defined blackout, hold, and drop behavior;
- a capture point;
- a comparison with audio running.

Keep broadcast and multicast traffic off the performance media network unless
that exact topology has been reviewed and measured.

Each result records where it came from: synthetic input, localhost OSC, an
external OSC peer, a packet capture, or watching a physical fixture. Without
external evidence the result is `PARTIAL`, never an assumed pass.

VERDICT: PARTIAL
