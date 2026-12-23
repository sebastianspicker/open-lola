import OpenLolaEvidenceModels
import OpenLolaSessionDomain
import OpenLolaContracts
// Matches echoes to the probes they answer in a bounded window and accounts RTT, loss and echo faults.
import Darwin
import Foundation

struct UdpPcmLoopbackProbeWindow {
    static let minimumCapacity = 1_024
    static let maximumCapacity = 65_536
    private static let sequenceOffset = 16
    private static let senderFrameIndexOffset = 24
    private static let senderHostTimeOffset = 32

    private struct Probe {
        var sequence: UInt64 = 0
        var sentAt: UInt64 = 0
        var bytes: Data
        var isSent = false
        var isEchoed = false
    }

    private var probes: [Probe]
    private let packetByteCount: Int
    private let framesPerPacket: UInt64
    private var nextSequence: UInt64 = 0
    private var expectedSequence: UInt64?
    private var rtts = PerformanceCounterWindow()
    private var maximumRttMicroseconds = 0.0
    private(set) var outstanding = 0
    private(set) var packetsEchoed = 0
    private(set) var uniqueEchoes = 0
    private(set) var duplicatePackets = 0
    private(set) var outOfOrderPackets = 0
    private(set) var lateEchoPackets = 0
    private(set) var malformedEchoPackets = 0
    private(set) var wrongSizeEchoPackets = 0
    private(set) var byteExactEcho = true

    var capacity: Int { probes.count }

    static func capacity(echoTimeoutMicroseconds: UInt64, intervalNanoseconds: UInt64) -> Int {
        let probesPerTimeout = echoTimeoutMicroseconds * 1_000 / max(1, intervalNanoseconds)
        return Int(min(max(probesPerTimeout, UInt64(minimumCapacity)), UInt64(maximumCapacity)))
    }

    init(capacity: Int, packetMode: UdpPcmPacketMode) throws {
        var template = makeProbePacket(sequenceNumber: 0, senderFrameIndex: 0, packetMode: packetMode)
        template.header.senderHostTimeNanoseconds = 1
        let bytes = try template.encoded()
        probes = [Probe](repeating: Probe(bytes: bytes), count: capacity)
        packetByteCount = bytes.count
        framesPerPacket = UInt64(packetMode.framesPerPacket)
    }

    /// Stamps the probe into its slot and returns the bytes to send. The slot's buffer is reused.
    mutating func prepare(sequence: UInt64, sentAt: UInt64) -> Data {
        let index = slot(sequence)
        if probes[index].isSent && !probes[index].isEchoed {
            outstanding -= 1
        }
        probes[index].sequence = sequence
        probes[index].sentAt = sentAt
        probes[index].isSent = true
        probes[index].isEchoed = false
        let frameIndex = sequence &* framesPerPacket
        probes[index].bytes.withUnsafeMutableBytes { bytes in
            bytes.storeBytes(of: sequence.littleEndian, toByteOffset: Self.sequenceOffset, as: UInt64.self)
            bytes.storeBytes(of: frameIndex.littleEndian, toByteOffset: Self.senderFrameIndexOffset, as: UInt64.self)
            bytes.storeBytes(of: sentAt.littleEndian, toByteOffset: Self.senderHostTimeOffset, as: UInt64.self)
        }
        outstanding += 1
        nextSequence = max(nextSequence, sequence &+ 1)
        return probes[index].bytes
    }

    /// Forgets a probe that never left this computer.
    mutating func discard(sequence: UInt64) {
        let index = slot(sequence)
        guard probes[index].isSent, probes[index].sequence == sequence else {
            return
        }
        probes[index].isSent = false
        outstanding -= 1
    }

    /// Returns the sequence of an echo that answers a probe in the window, for the first time or again.
    @discardableResult
    mutating func record(echo: UnsafeRawBufferPointer, receivedAt: UInt64) -> UInt64? {
        guard echo.count == packetByteCount else {
            wrongSizeEchoPackets += 1
            return nil
        }
        let sequence = UInt64(littleEndian: echo.loadUnaligned(fromByteOffset: Self.sequenceOffset, as: UInt64.self))
        let index = slot(sequence)
        let isInWindow = probes[index].isSent && probes[index].sequence == sequence
        let matches = isInWindow && probes[index].bytes.withUnsafeBytes { sent in
            sent.count == echo.count && memcmp(sent.baseAddress, echo.baseAddress, echo.count) == 0
        }
        guard matches else {
            recordUnmatched(echo, isLate: !isInWindow && sequence < nextSequence)
            return nil
        }
        if let expectedSequence, sequence < expectedSequence {
            outOfOrderPackets += 1
        }
        expectedSequence = sequence &+ 1
        packetsEchoed += 1
        if probes[index].isEchoed {
            duplicatePackets += 1
            return sequence
        }
        probes[index].isEchoed = true
        outstanding -= 1
        uniqueEchoes += 1
        let rtt = receivedAt >= probes[index].sentAt ? Double(receivedAt - probes[index].sentAt) / 1_000 : 0
        rtts.record(rtt)
        maximumRttMicroseconds = max(maximumRttMicroseconds, rtt)
        return sequence
    }

    private mutating func recordUnmatched(_ echo: UnsafeRawBufferPointer, isLate: Bool) {
        guard (try? UdpPcmPacket.decode(Data(echo))) != nil else {
            malformedEchoPackets += 1
            return
        }
        if isLate {
            lateEchoPackets += 1
        } else {
            byteExactEcho = false
        }
    }

    private func slot(_ sequence: UInt64) -> Int {
        Int(sequence % UInt64(probes.count))
    }

    /// Percentiles and jitter come from the retained RTT window; the maximum covers every echo.
    func summary(
        packetsSent: Int,
        fatalReceiveErrors: Int
    ) -> (metrics: UdpPcmLoopbackMetrics, averageRttMicroseconds: Double) {
        let samples = rtts.orderedSamples
        var rtt = loopbackTimingMetrics(for: samples)
        rtt.maxMicroseconds = maximumRttMicroseconds
        let delivery = UdpPcmLoopbackMetrics.Delivery(
            packetsSent: packetsSent,
            packetsEchoed: packetsEchoed,
            lostPackets: max(0, packetsSent - uniqueEchoes),
            duplicatePackets: duplicatePackets,
            outOfOrderPackets: outOfOrderPackets,
            malformedEchoPackets: malformedEchoPackets,
            wrongSizeEchoPackets: wrongSizeEchoPackets,
            fatalReceiveErrors: fatalReceiveErrors,
            lateEchoPackets: lateEchoPackets
        )
        let timing = UdpPcmLoopbackMetrics.Timing(
            rtt: rtt,
            oneWayEstimateMicroseconds: rtt.p50Microseconds / 2,
            jitterP99Microseconds: jitterP99Microseconds(for: samples)
        )
        return (
            UdpPcmLoopbackMetrics(delivery: delivery, byteExactEcho: byteExactEcho, timing: timing),
            average(samples)
        )
    }
}
