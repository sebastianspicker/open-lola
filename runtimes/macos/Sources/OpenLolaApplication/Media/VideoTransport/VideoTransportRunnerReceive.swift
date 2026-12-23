import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Receives bounded video datagrams, detects truncation, and feeds fragments into reassembly and rendering outside the send scheduler.
import Darwin
import Dispatch
import Foundation

let videoTransportPostTransmitLoopbackDrainMaximumNanoseconds: UInt64 = 250_000_000

func drainVideoFragments(
    socketContext: VideoTransportSocketContext,
    configuration: VideoTransportRunConfiguration,
    context: inout VideoTransportRunContext,
    totalGeneratedFrames: Int,
    deadline: UInt64
) throws {
    try drainVideoFragmentsUntilTarget(
        totalGeneratedFrames: totalGeneratedFrames,
        receivedFrameCount: { context.reassembler.metrics.framesReassembled },
        deadline: deadline,
        receiveFragmentIfAvailable: {
            try receiveVideoFragmentIfAvailable(
                socketContext: socketContext,
                configuration: configuration,
                context: &context,
                reassemblySignal: nil
            )
        },
        waitForReadableSocket: { timeoutMicroseconds in
            _ = try waitForReadableSocket(
                socket: socketContext.socket,
                timeoutMicroseconds: timeoutMicroseconds
            )
        }
    )
}

func drainVideoFragmentsUntilTarget(
    totalGeneratedFrames: Int,
    receivedFrameCount: () -> Int,
    deadline: UInt64,
    now: () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
    receiveFragmentIfAvailable: () throws -> Bool,
    waitForReadableSocket: (UInt64) throws -> Void
) rethrows {
    while now() < deadline && receivedFrameCount() < totalGeneratedFrames {
        guard try receiveFragmentIfAvailable() else {
            let currentTime = now()
            let remaining = deadline > currentTime ? deadline - currentTime : 0
            guard remaining > 0 else { break }
            try waitForReadableSocket(remaining / 1_000)
            continue
        }
    }
}

func drainVideoTransportLoopbackAfterTransmitIfNeeded(
    socketContext: VideoTransportSocketContext,
    configuration: VideoTransportRunConfiguration,
    context: inout VideoTransportRunContext
) throws {
    let totalCompletedSendFrames = videoTransportTotalFramesCompletedSend(context.streamStates)
    guard let deadline = videoTransportPostTransmitLoopbackDrainDeadline(
        loopbackSelfProbe: socketContext.loopbackSelfProbe,
        totalCompletedSendFrames: totalCompletedSendFrames,
        reassembledFrames: context.reassembler.metrics.framesReassembled,
        start: DispatchTime.now().uptimeNanoseconds
    ) else {
        return
    }
    try drainVideoFragments(
        socketContext: socketContext,
        configuration: configuration,
        context: &context,
        totalGeneratedFrames: totalCompletedSendFrames,
        deadline: deadline
    )
}

func videoTransportPostTransmitLoopbackDrainDeadline(
    loopbackSelfProbe: Bool,
    totalCompletedSendFrames: Int,
    reassembledFrames: Int,
    start: UInt64,
    maximumWaitNanoseconds: UInt64 = videoTransportPostTransmitLoopbackDrainMaximumNanoseconds
) -> UInt64? {
    guard loopbackSelfProbe, reassembledFrames < totalCompletedSendFrames else {
        return nil
    }
    return start <= UInt64.max - maximumWaitNanoseconds
        ? start + maximumWaitNanoseconds
        : UInt64.max
}

func drainAvailableVideoFragments(
    socketContext: VideoTransportSocketContext,
    configuration: VideoTransportRunConfiguration,
    context: inout VideoTransportRunContext,
    deadline: UInt64
) throws {
    while DispatchTime.now().uptimeNanoseconds < deadline,
          try receiveVideoFragmentIfAvailable(
        socketContext: socketContext,
        configuration: configuration,
        context: &context
    ) {}
}

private func receiveVideoFragmentIfAvailable(
    socketContext: VideoTransportSocketContext,
    configuration: VideoTransportRunConfiguration,
    context: inout VideoTransportRunContext,
    reassemblySignal: DispatchSemaphore? = nil
) throws -> Bool {
    guard let datagram = try receiveVideoDatagramIfAvailable(
        socket: socketContext.socket,
        maxPacketBytes: configuration.maxPacketBytes
    ) else {
        return false
    }
    let receivedAtNanoseconds = DispatchTime.now().uptimeNanoseconds
    guard !datagram.isTruncated else {
        rejectVideoTransportDatagram(truncatedAt: configuration.maxPacketBytes, context: &context)
        return true
    }
    guard let reassembled = reassembleVideoTransportDatagram(datagram.data, context: &context) else {
        rejectVideoTransportDatagram(context: &context)
        return true
    }
    context.reassemblyDurations.record(reassembled.durationMicroseconds)
    guard let packet = reassembled.value else {
        return true
    }
    if let reassemblySignal {
        reassemblySignal.signal()
    }
    let reassembledAtNanoseconds = DispatchTime.now().uptimeNanoseconds
    let renderAtNanoseconds = DispatchTime.now().uptimeNanoseconds
    recordVideoTransportReassembledFrame(streamID: packet.streamID, states: &context.streamStates)
    context.receiver.receive(packet)
    context.renderer.submit(
        VideoOutputFrame(
            packet: packet,
            receivedAtNanoseconds: receivedAtNanoseconds,
            reassembledAtNanoseconds: reassembledAtNanoseconds
        ),
        renderAtNanoseconds: renderAtNanoseconds
    )
    let outputAtNanoseconds = DispatchTime.now().uptimeNanoseconds
    if let rendered = context.renderer.renderNext(
        renderAtNanoseconds: renderAtNanoseconds,
        outputAtNanoseconds: outputAtNanoseconds
    ) {
        recordVideoTransportRenderedFrame(streamID: rendered.streamID, states: &context.streamStates)
    }
    if socketContext.loopbackSelfProbe,
       packet.timestampBasis == .hostUptimeNanoseconds,
       receivedAtNanoseconds >= packet.timestampNanoseconds {
        context.frameAges.record(Double(receivedAtNanoseconds - packet.timestampNanoseconds) / 1_000)
    }
    return true
}

/// nil for anything the network may send that is not a fragment of a configured stream.
private func reassembleVideoTransportDatagram(
    _ data: Data,
    context: inout VideoTransportRunContext
) -> (value: VideoTransportPacket?, durationMicroseconds: Double)? {
    do {
        let fragment = try VideoTransportFragment.decode(data)
        // Per-stream state downstream must not grow with stream numbers this run never sends.
        guard context.streamStates.contains(where: { $0.streamID == fragment.streamID }) else { return nil }
        let reassembled = try LatencyBenchmark.measure {
            try context.reassembler.receive(fragment)
        }
        return (reassembled.value, reassembled.durationMicroseconds)
    } catch {
        return nil
    }
}

private func rejectVideoTransportDatagram(
    truncatedAt maxPacketBytes: Int? = nil,
    context: inout VideoTransportRunContext
) {
    context.rejectedDatagrams = saturatingOpenLolaCounterSum(context.rejectedDatagrams, 1)
    guard let maxPacketBytes, !context.loggedTruncation else { return }
    context.loggedTruncation = true
    logVideoTransportDatagramTruncationWarning(maxPacketBytes: maxPacketBytes)
}

private func receiveVideoDatagramIfAvailable(
    socket: Int32,
    maxPacketBytes: Int
) throws -> (data: Data, isTruncated: Bool)? {
    var buffer = [UInt8](repeating: 0, count: maxPacketBytes)
    var flags: Int32 = 0
    var savedErrno: Int32 = 0
    let received = buffer.withUnsafeMutableBytes { bytes in
        var vector = iovec(iov_base: bytes.baseAddress, iov_len: bytes.count)
        return withUnsafeMutablePointer(to: &vector) { vectorPointer in
            var message = msghdr()
            message.msg_iov = vectorPointer
            message.msg_iovlen = 1
            let count = recvmsg(socket, &message, MSG_DONTWAIT)
            savedErrno = errno
            flags = message.msg_flags
            return count
        }
    }
    if received < 0 {
        if savedErrno == EAGAIN || savedErrno == EWOULDBLOCK {
            return nil
        }
        throw UdpPcmRouteProbeError.receiveFailed(savedErrno)
    }
    return (Data(buffer[0..<received]), flags & MSG_TRUNC != 0)
}

private func logVideoTransportDatagramTruncationWarning(maxPacketBytes: Int) {
    let message = "warning: video transport UDP datagram is longer than the configured maxPacketBytes "
        + "(\(maxPacketBytes)); it was rejected\n"
    FileHandle.standardError.write(Data(message.utf8))
}
