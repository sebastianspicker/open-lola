# Open LoLa protocol

This is Open LoLa's own direct-peer control and media protocol, implemented in
the macOS runtime and tested on localhost. It is separate from the LoLa
compatibility behavior in the Rust station and the macOS LoLa connector.

## Evidence labels

| Protocol element | Label |
|---|---|
| UDP, monotonic time, sequence numbers, stream IDs, DSCP, and PTP concepts | `public standard` |
| Message names, JSON fields, media envelopes, packet headers, and profile rules | `original open-lola design` |
| Physical performance thresholds | `experimentally derived requirement` |

## Control plane

Control messages are compact, deterministic JSON, sent outside the audio
callback. Message types cover:

- peer identity and capabilities;
- session proposal, acceptance, and rejection;
- audio metadata;
- media start and pause;
- metrics, errors, and shutdown.

An accepted configuration names the session, peers, audio and video streams,
latency and RX profiles, endpoints, MTU, metrics interval, and reconnect
deadline.

A peer rejects incompatible profiles, duplicate or invalid stream IDs, malformed
endpoints, unsupported formats, and any media start before the session is
accepted. Audio metadata is advisory; safe playback never depends on it.

### Setup over UDP

Setup is, in order: the initiator's hello and capabilities, the responder's hello
and capabilities, the initiator's proposal, the responder's accept, then audio
metadata and media start from each side. Any of these can be lost.

- A peer that waits for a message repeats its own last one, first after 1 s and
  then every 250 ms. While it waits for the peer's media start it repeats its
  audio metadata too. A setup that loses nothing sends nothing twice.
- A message with the same bytes as one already accepted from the configured peer
  does not reach the state machine again. The responder answers it with the bytes
  it sent before, at most once per 100 ms for each message type; hello and
  capabilities only until it has accepted the proposal. The initiator only
  repeats on its own timer, so two peers cannot keep each other sending.
- A message of a later step that overtakes the awaited one is held until its
  turn. Any other message out of order, and one that names another session, is
  counted as dropped and left out, so repeats of an earlier attempt do not end a
  peer that was started again. A responder that waits for the proposal takes a
  new hello or new capabilities as the start of a new attempt.
- A send that the system refuses, because the other computer is still off for
  example, counts as a lost message.
- Media that waits in the sockets when a peer starts its own media belongs to an
  earlier session and is discarded.
- Media from the peer stands in for its media start, because a peer sends media
  only after its setup. No setup message is answered once a side is in media.
- Repeats do not extend the time limit for each awaited message.

A responder that refuses the proposal, or finds that the peer IDs do not match,
sends `sessionReject` three times, 50 ms apart, and ends with its own error. The
reason is one line of at most 512 characters without IDs or paths. The message
carries no session ID: the initiator takes it from the configured peer address
while its own setup is running, and ignores it after the accept.

A peer of an earlier revision repeats nothing and ends its setup on most
repeated messages, so both peers need this revision to recover from every loss.

A peer that fails while media is running sends one `error` message marked fatal,
and the receiver ends its run. While media is running, a repeated, late or
invalid control message is dropped without ending the session.

## Media plane

The UDP media envelope carries protocol version, payload type, stream, sequence,
monotonic timestamp, and a bounded payload length. Payload types are
multichannel PCM fragments, timing and metrics, raw or codec video fragments,
and keepalive.

UDP PCM v2 splits one audio deadline into contiguous channel ranges that share
sample, format, and timing fields. Video fragments carry frame identity,
dimensions, format, payload offsets, and a fingerprint. Before delivering
anything, the receiver checks nested metadata, source and stream identity,
bounds, completeness, duplicates or stale data, and the profile policy.

The fastest media paths never retransmit. Audio applies the negotiated loss
behavior, and video drops incomplete or expired frames. Media never travels on
the control socket.

UDP PCM v1 is a smaller format for diagnostics and fallback. Any channel
reduction or fallback to v1 must be visible. Migrations of saved reports follow
[source contracts](source-contracts.md).

## CLI probes

The macOS CLI can run source, synthetic, localhost, and manual-address probes for
capability negotiation, two-peer sessions, mesh topology and runtime, latency
profiles, RX buffering, and AV transport. Each probe writes a report ending in a
verdict line. A localhost report stays `PARTIAL` for any physical or
reference-peer claim.

## Security

The protocol does not authenticate peers, prevent replay, or protect media
confidentiality or integrity. Use it only on trusted, isolated networks as
described in [SECURITY.md](../SECURITY.md).
