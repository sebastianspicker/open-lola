import OpenLolaEvidenceModels
import OpenLolaSessionDomain
import OpenLolaContracts
// Runs connected sender and receiver loops, accumulates packet metrics, and prepares endpoint report context outside command orchestration.
import Darwin
import Dispatch
import Foundation

struct UdpPcmSenderLoopResult: Equatable, Sendable {
    var packetsSent: Int
    var sendErrors: Int
}

func runConnectedSenderLoop(
    socket: Int32,
    configuration: UdpPcmRouteRunConfiguration
) throws -> UdpPcmSenderLoopResult {
    var packetsSent = 0
    var sendErrors = 0
    let intervalNanoseconds = packetIntervalNanoseconds(configuration.packetMode)
    let start = DispatchTime.now().uptimeNanoseconds

    for index in 0..<configuration.packetCount {
        let nextDeadline = start + (UInt64(index + 1) * intervalNanoseconds)
        do {
            var outcome = UdpPcmProbeSendOutcome.busy
            _ = try sendWithShortRetry(retryDeadline: nextDeadline) {
                let packet = makeProbePacket(
                    sequenceNumber: UInt64(index),
                    senderFrameIndex: UInt64(index * configuration.packetMode.framesPerPacket),
                    packetMode: configuration.packetMode
                )
                outcome = try sendProbeDatagram(try packet.encoded(), socket: socket)
                // A refusal reports that nothing listens; it is counted as it is, not retried.
                return outcome != .busy
            }
            if outcome == .sent {
                packetsSent += 1
            } else {
                sendErrors += 1
            }
        } catch UdpPcmRouteProbeError.sendFailed {
            sendErrors += 1
        } catch UdpPcmRouteProbeError.shortSend {
            sendErrors += 1
        } catch {
            throw error
        }

        sleepUntilUptimeNanoseconds(nextDeadline)
    }

    return UdpPcmSenderLoopResult(packetsSent: packetsSent, sendErrors: sendErrors)
}

func runReceiverLoop(
    socket: Int32,
    configuration: UdpPcmRouteRunConfiguration
) throws -> UdpPcmRouteReport {
    let result = try collectReceiverMetrics(
        socket: socket,
        configuration: configuration
    )
    let context = try continuousReceiverReportContext(
        configuration: configuration,
        result: result
    )
    return UdpPcmRouteReport(
        identity: .init(
            id: configuration.reportID ?? "m05-continuous-receiver-\(UUID().uuidString)",
            title: configuration.title ?? "Continuous UDP PCM route receiver report",
            capturedAt: ISO8601DateFormatter().string(from: Date()),
            route: RouteIdentity(
                label: configuration.routeLabel,
                topology: configuration.routeTopology
            ),
            routeKind: configuration.routeKind
        ),
        endpoints: .init(
            sender: configuration.sender,
            receiver: continuousReceiverEndpoint(configuration.receiver, hostName: context.hostName)
        ),
        measurement: .init(
            packetMode: configuration.packetMode,
            measuredDurationSeconds: configuration.durationSeconds,
            network: UdpPcmNetworkProfile(
                linkRateMbps: configuration.linkRateMbps,
                vlan: configuration.vlan,
                multicastPolicy: configuration.multicastPolicy,
                dscp: dscpObservation(configuration),
                packetCapture: configuration.packetCapture
            ),
            metrics: continuousReceiverMetrics(
                configuration: configuration,
                result: result,
                context: context
            )
        ),
        outcome: .init(
            verdict: configuration.verdict,
            notes: continuousReceiverNotes(configuration: configuration, result: result)
        )
    )
}

private func continuousReceiverNotes(
    configuration: UdpPcmRouteRunConfiguration,
    result: UdpPcmReceiverLoopResult
) -> String {
    var notes = (configuration.notes ?? defaultReceiverNotes(for: configuration))
        + " Packet age is relative to the fastest packet within"
        + " \(UdpPcmReceiverMetricsAccumulator.referenceSeconds) s and is no one-way delay."
    if let trend = result.transitTrendMicroseconds {
        notes += " The fastest transit moved by \(Int(trend.rounded())) us over the run: clock drift or another route."
    }
    if result.packetsReceived == 0 {
        notes += " Nothing arrived from the sender."
    }
    if result.packetsReceived > UdpPcmReceiverMetricsAccumulator.windowCapacity {
        notes += " Age percentiles and jitter cover the last"
            + " \(UdpPcmReceiverMetricsAccumulator.windowCapacity) packets; the maximum covers the whole run."
    }
    return notes
}

struct ContinuousReceiverReportContext {
    var lostPackets: Int
    var packetAge: UdpPcmPacketAgeMetrics
    var hostName: String
    var rxPolicy: RxBufferPolicy
}

func continuousReceiverReportContext(
    configuration: UdpPcmRouteRunConfiguration,
    result: UdpPcmReceiverLoopResult
) throws -> ContinuousReceiverReportContext {
    ContinuousReceiverReportContext(
        lostPackets: max(0, configuration.packetCount - result.uniquePacketsReceived),
        packetAge: routePacketAge(result),
        hostName: Host.current().localizedName ?? "localhost",
        rxPolicy: try RxBufferPolicy.direct(
            framesPerPacket: configuration.packetMode.framesPerPacket,
            sampleRateHertz: configuration.packetMode.sampleRateHertz,
            targetPackets: 1
        )
    )
}

private func routePacketAge(_ result: UdpPcmReceiverLoopResult) -> UdpPcmPacketAgeMetrics {
    var packetAge = packetAgeMetrics(for: result.ages)
    packetAge.maxMicroseconds = result.maximumAgeMicroseconds
    return packetAge
}

func continuousReceiverEndpoint(
    _ receiver: UdpPcmRouteEndpoint,
    hostName: String
) -> UdpPcmRouteEndpoint {
    UdpPcmRouteEndpoint(
        label: receiver.label,
        hostName: receiver.hostName == "localhost" ? hostName : receiver.hostName,
        interfaceName: receiver.interfaceName,
        ipAddress: receiver.ipAddress
    )
}

func continuousReceiverMetrics(
    configuration: UdpPcmRouteRunConfiguration,
    result: UdpPcmReceiverLoopResult,
    context: ContinuousReceiverReportContext
) -> UdpPcmRouteMetrics {
    UdpPcmRouteMetrics(
        delivery: .init(
            packetsSent: configuration.packetCount,
            packetsReceived: result.packetsReceived,
            lostPackets: context.lostPackets,
            latePackets: result.latePackets,
            reorderedPackets: result.reorderedPackets,
            duplicatePackets: result.duplicatePackets,
            receiveErrors: result.receiveErrors
        ),
        timing: .init(
            packetAge: context.packetAge,
            jitterP99Microseconds: jitterP99Microseconds(for: result.ages),
            playoutTargetMicroseconds: playoutTargetMicroseconds(configuration.packetMode)
        ),
        hiddenPlayoutGrowthDetected: false,
        rxBuffer: continuousReceiverRxBuffer(result: result, context: context)
    )
}

func continuousReceiverRxBuffer(
    result: UdpPcmReceiverLoopResult,
    context: ContinuousReceiverReportContext
) -> RxBufferRuntimeSnapshot {
    let maximumObservedBufferedPackets = result.packetsReceived > 0 ? 1 : 0
    let targetObservation = RxBufferRuntimeSnapshot.TargetObservation(
        maximumObservedBufferedPackets: maximumObservedBufferedPackets
    )
    let packetCounters = RxBufferRuntimeSnapshot.PacketCounters(
        latePackets: result.latePackets,
        duplicatePackets: result.duplicatePackets,
        reorderedPackets: result.reorderedPackets
    )
    return RxBufferRuntimeSnapshot(
        policy: context.rxPolicy,
        targetObservation: targetObservation,
        packetCounters: packetCounters
    )
}

/// How long the receiver waits for the sender's first packet before its measuring window would start.
private let routeReceiverStartLimitSeconds = 30
private let routeReceiverGraceSeconds = 1

func collectReceiverMetrics(
    socket: Int32,
    configuration: UdpPcmRouteRunConfiguration,
    startLimitSeconds: Int = routeReceiverStartLimitSeconds
) throws -> UdpPcmReceiverLoopResult {
    let expectedByteCount = expectedByteCount(configuration.packetMode)
    var deadline = try routeDeadlineNanoseconds(durationSeconds: startLimitSeconds)
    var isStarted = false
    let playoutTarget = playoutTargetMicroseconds(configuration.packetMode)
    var accumulator = UdpPcmReceiverMetricsAccumulator(expectedPacketCount: configuration.packetCount)
    var receiver = RouteDatagramReceiver(
        socket: socket,
        byteCount: expectedByteCount,
        peer: configuration.peer
    )

    while DispatchTime.now().uptimeNanoseconds < deadline
        && accumulator.uniquePacketsReceived < configuration.packetCount {
        guard let received = try receiver.receive() else {
            try waitForReadableSocket(socket: socket, timeoutMicroseconds: 1_000)
            continue
        }
        let receivedAt = DispatchTime.now().uptimeNanoseconds
        guard let data = received,
              let packet = try? UdpPcmPacket.decode(data),
              packet.matches(configuration.packetMode),
              packet.header.sequenceNumber < UInt64(max(0, configuration.packetCount)) else {
            accumulator.receiveErrors += 1
            continue
        }
        accumulator.record(packet: packet, receivedAt: receivedAt, playoutTarget: playoutTarget)
        if !isStarted {
            isStarted = true
            deadline = try routeDeadlineNanoseconds(
                durationSeconds: configuration.durationSeconds + routeReceiverGraceSeconds
            )
        }
    }

    return accumulator.result()
}

private struct RouteDatagramReceiver {
    let socket: Int32
    let byteCount: Int
    /// The sender's address when `--peer` is a numeric IPv4 address; other sources are refused.
    let source: in_addr_t?
    var buffer: [UInt8]

    init(socket: Int32, byteCount: Int, peer: String) {
        self.socket = socket
        self.byteCount = byteCount
        var address = in_addr()
        let isNumeric = peer.withCString { inet_pton(AF_INET, $0, &address) } == 1
        source = isNumeric && address.s_addr != INADDR_ANY ? address.s_addr : nil
        buffer = [UInt8](repeating: 0, count: byteCount + 1)
    }

    /// `nil` when nothing is queued; `.some(nil)` for a datagram of the wrong size or source.
    mutating func receive() throws -> Data?? {
        var address = sockaddr_in()
        var addressLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        let (received, savedErrno) = receiveUdpDatagramFrom(
            UdpDatagramReceiveRequest(socket: socket, byteCount: buffer.count, flags: MSG_DONTWAIT),
            buffer: &buffer,
            address: &address,
            addressLength: &addressLength
        )
        if received < 0 {
            // ICMP errors and interrupted calls leave the socket usable.
            guard [EAGAIN, EWOULDBLOCK, ECONNREFUSED, ECONNRESET, EINTR].contains(savedErrno) else {
                throw UdpPcmRouteProbeError.receiveFailed(savedErrno)
            }
            return nil
        }
        guard received > 0 else {
            return nil
        }
        guard received <= byteCount, source == nil || address.sin_addr.s_addr == source else {
            return .some(nil)
        }
        return Data(buffer.prefix(received))
    }
}
