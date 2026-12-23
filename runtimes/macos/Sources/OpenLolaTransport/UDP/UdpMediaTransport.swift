import OpenLolaEvidenceModels
import OpenLolaSessionDomain
import OpenLolaContracts
// Implements UdpMediaTransport media transport boundary, separating packet I/O from session policy.
import Darwin
import Dispatch
import Foundation

/// Provides the UdpMediaTransport boundary that isolates I/O lifetime from UDP media transport policy.
public final class UdpMediaTransport: @unchecked Sendable {
    public let localEndpoint: SessionNetworkEndpoint
    public let requestedDscp: Int?
    public let bufferProfile: UdpSocketBufferProfile
    public var metrics: UdpMediaMetrics {
        stateLock.lock()
        defer { stateLock.unlock() }
        var snapshot = metricsState
        snapshot.packetizationDuration = packetizationWindow.summary
        snapshot.depacketizationDuration = depacketizationWindow.summary
        return snapshot
    }

    let descriptor: Int32
    let stateLock = NSLock()
    private var metricsState = UdpMediaMetrics()
    private var packetizationWindow = PerformanceCounterWindow()
    private var depacketizationWindow = PerformanceCounterWindow()
    private var receiveWindowByStream: [UdpMediaSequenceKey: UdpMediaStreamReceiveWindow] = [:]
    private var receiveStreamOrder: [UdpMediaSequenceKey] = []
    private var receiveScratch: [UInt8] = []
    // Used only by the blocking receive, which runs without the state lock on a single reader.
    private var blockingReceiveScratch: [UInt8] = []
    private var sendScratch = Data()
    private var jitterState = UdpMediaJitterState()
    var isClosed = false

    static let maximumTrackedReceiveStreams = 256

    private init(
        descriptor: Int32,
        localEndpoint: SessionNetworkEndpoint,
        requestedDscp: Int?,
        bufferProfile: UdpSocketBufferProfile
    ) {
        self.descriptor = descriptor
        self.localEndpoint = localEndpoint
        self.requestedDscp = requestedDscp
        self.bufferProfile = bufferProfile
    }

    deinit {
        close()
    }

    public static func bindLoopback(
        receiveTimeoutSeconds: Int = 1,
        dscp: Int? = nil,
        bufferProfile: UdpSocketBufferProfile = .realtimeAudio
    ) throws -> UdpMediaTransport {
        try bind(
            host: "127.0.0.1",
            receiveTimeoutSeconds: receiveTimeoutSeconds,
            dscp: dscp,
            bufferProfile: bufferProfile
        ) { descriptor in
            try OpenLolaTransport.bindLoopback(descriptor, port: 0)
        }
    }

    public static func bindIPv4(
        host: String,
        port: UInt16,
        receiveTimeoutSeconds: Int = 1,
        dscp: Int? = nil,
        bufferProfile: UdpSocketBufferProfile = .realtimeAudio
    ) throws -> UdpMediaTransport {
        try bind(
            host: host,
            receiveTimeoutSeconds: receiveTimeoutSeconds,
            dscp: dscp,
            bufferProfile: bufferProfile
        ) { descriptor in
            try OpenLolaTransport.bindIPv4(descriptor, host: host, port: port.bigEndian)
        }
    }

    private static func bind(
        host: String,
        receiveTimeoutSeconds: Int,
        dscp: Int?,
        bufferProfile: UdpSocketBufferProfile,
        operation: (Int32) throws -> Void
    ) throws -> UdpMediaTransport {
        let descriptor = try makeUdpSocket(
            receiveTimeoutSeconds: receiveTimeoutSeconds,
            bufferProfile: bufferProfile
        )
        var succeeded = false
        defer {
            if !succeeded {
                closeUdpSocket(descriptor)
            }
        }
        if let dscp {
            try validateDscp(dscp)
            try setDscp(dscp, socket: descriptor)
        }
        try operation(descriptor)
        let endpoint = SessionNetworkEndpoint(
            host: host,
            port: UInt16(bigEndian: try boundPort(descriptor))
        )
        succeeded = true
        return UdpMediaTransport(
            descriptor: descriptor,
            localEndpoint: endpoint,
            requestedDscp: dscp,
            bufferProfile: bufferProfile
        )
    }

    public func connect(to peer: SessionNetworkEndpoint) throws {
        try peer.validate(fieldPrefix: "peer")
        try withOpenSocketLock {
            try connectUdpSocket(descriptor, host: peer.host, port: peer.port.bigEndian)
        }
    }

    public func send(_ packet: UdpMediaPacket) throws {
        try trySend(packet).requireSent()
    }

    package func trySend(_ packet: UdpMediaPacket) throws -> UdpDatagramSendResult {
        let validationStart = DispatchTime.now().uptimeNanoseconds
        try packet.validateForEncoding()
        let validationDuration = mediaTransportElapsedMicroseconds(since: validationStart)
        return try withOpenSocketLock {
            let encodingStart = DispatchTime.now().uptimeNanoseconds
            packet.encodePrevalidated(into: &sendScratch)
            let encodingDuration = mediaTransportElapsedMicroseconds(since: encodingStart)
            packetizationWindow.record(validationDuration + encodingDuration)
            let result = try trySendConnectedDatagram(
                sendScratch,
                socket: descriptor,
                nonBlocking: bufferProfile.usesNonBlockingSend
            )
            if result == .sent {
                recordSent(byteCount: sendScratch.count)
            }
            return result
        }
    }

    package func trySendPreparedPcmV2Datagram(
        _ payload: UnsafeRawBufferPointer,
        sequenceNumber: UInt64,
        senderFrameIndex: UInt64,
        senderHostTimeNanoseconds: UInt64,
        fragment: UdpPcmV2ChannelFragmentPlan,
        mode: AudioTransportMode
    ) throws -> UdpDatagramSendResult {
        guard senderHostTimeNanoseconds > 0 else {
            throw UdpPcmV2PacketError.invalidTimestamp(senderHostTimeNanoseconds)
        }
        return try withOpenSocketLock {
            let start = DispatchTime.now().uptimeNanoseconds
            try UdpPcmV2Packetizer.encodePreparedMediaDatagram(
                payload,
                sequenceNumber: sequenceNumber,
                senderFrameIndex: senderFrameIndex,
                senderHostTimeNanoseconds: senderHostTimeNanoseconds,
                fragment: fragment,
                mode: mode,
                into: &sendScratch
            )
            packetizationWindow.record(
                mediaTransportElapsedMicroseconds(since: start)
            )
            let result = try trySendConnectedDatagram(
                sendScratch,
                socket: descriptor,
                nonBlocking: bufferProfile.usesNonBlockingSend
            )
            if result == .sent {
                recordSent(byteCount: sendScratch.count)
            }
            return result
        }
    }

    package func trySendNextPreparedVideoDatagram(
        _ cursor: inout UdpMediaPreparedVideoCursor
    ) throws -> UdpDatagramSendResult? {
        return try withOpenSocketLock {
            let start = DispatchTime.now().uptimeNanoseconds
            guard cursor.encodeNext(into: &sendScratch) else {
                return nil
            }
            packetizationWindow.record(
                mediaTransportElapsedMicroseconds(since: start)
            )
            let result = try trySendConnectedDatagram(
                sendScratch,
                socket: descriptor,
                nonBlocking: bufferProfile.usesNonBlockingSend
            )
            if result == .sent {
                recordSent(byteCount: sendScratch.count)
            } else {
                // The caller keeps and retries the frame; the refused fragment must not be skipped.
                cursor.rewindOne()
            }
            return result
        }
    }

    public func sendRawDatagram(_ data: Data) throws {
        try trySendRawDatagram(data).requireSent()
    }

    package func trySendRawDatagram(_ data: Data) throws -> UdpDatagramSendResult {
        try withOpenSocketLock {
            let result = try trySendConnectedDatagram(
                data,
                socket: descriptor,
                nonBlocking: bufferProfile.usesNonBlockingSend
            )
            if result == .sent {
                recordSent(byteCount: data.count)
            }
            return result
        }
    }

    public func receive(maxByteCount: Int) throws -> UdpMediaPacket {
        try receiveDecoded(maxByteCount: maxByteCount).packet
    }

    public func receiveDecoded(maxByteCount: Int) throws -> UdpMediaDecodedPacket {
        let socket = try openSocketDescriptor()
        var received = try receiveBlockingDatagramReportingOversize(
            socket: socket,
            byteCount: maxByteCount,
            buffer: &blockingReceiveScratch
        )
        var skipped = 0
        while received.isOversize {
            try requireSocketOpenAfterBlockingOperation()
            recordOversizeReceived()
            skipped += 1
            guard skipped < Self.maximumOversizeSkipsPerReceive else {
                throw UdpPcmRouteProbeError.receiveFailed(EAGAIN)
            }
            received = try receiveBlockingDatagramReportingOversize(
            socket: socket,
            byteCount: maxByteCount,
            buffer: &blockingReceiveScratch
        )
        }
        let data = received.data
        try requireSocketOpenAfterBlockingOperation()
        let receivedAt = DispatchTime.now().uptimeNanoseconds
        return try decodeReceived(data, receivedAt: receivedAt)
    }

    public func tryReceive(maxByteCount: Int) throws -> UdpMediaPacket? {
        try tryReceiveDecoded(maxByteCount: maxByteCount)?.packet
    }

    public func tryReceiveDecoded(maxByteCount: Int) throws -> UdpMediaDecodedPacket? {
        var received = try receiveDatagramOrOversize(maxByteCount: maxByteCount)
        var skipped = 0
        while received.isOversize {
            recordOversizeReceived()
            skipped += 1
            guard skipped < Self.maximumOversizeSkipsPerReceive else {
                return nil
            }
            received = try receiveDatagramOrOversize(maxByteCount: maxByteCount)
        }
        guard let data = received.data else {
            return nil
        }
        let receivedAt = DispatchTime.now().uptimeNanoseconds
        return try decodeReceived(data, receivedAt: receivedAt)
    }

    private func receiveDatagramOrOversize(maxByteCount: Int) throws -> (data: Data?, isOversize: Bool) {
        try withOpenSocketLock {
            try receiveDatagramReportingOversize(
                socket: descriptor,
                byteCount: maxByteCount,
                buffer: &receiveScratch,
                includingEmptyDatagrams: true
            )
        }
    }

    public func tryReceiveRawDatagram(maxByteCount: Int) throws -> Data? {
        try withOpenSocketLock {
            var received = try receiveDatagramReportingOversize(
                socket: descriptor,
                byteCount: maxByteCount,
                buffer: &receiveScratch,
                includingEmptyDatagrams: true
            )
            // Truncated datagrams must not look like complete packets; drop them and keep draining.
            // An empty datagram is no packet either, and a nil result would mean the queue is empty.
            var skipped = 0
            while received.isOversize || received.data?.isEmpty == true {
                // withOpenSocketLock holds stateLock, so count inline rather than via recordOversizeReceived.
                if received.isOversize {
                    metricsState.oversizeDatagrams = saturatingOpenLolaCounterSum(metricsState.oversizeDatagrams ?? 0, 1)
                } else {
                    metricsState.malformedPackets = saturatingOpenLolaCounterSum(metricsState.malformedPackets, 1)
                }
                skipped += 1
                guard skipped < Self.maximumOversizeSkipsPerReceive else {
                    return nil
                }
                received = try receiveDatagramReportingOversize(
                    socket: descriptor,
                    byteCount: maxByteCount,
                    buffer: &receiveScratch,
                    includingEmptyDatagrams: true
                )
            }
            let data = received.data
            if let data {
                metricsState.packetsReceived = saturatingOpenLolaCounterSum(metricsState.packetsReceived, 1)
                metricsState.bytesReceived = saturatingOpenLolaCounterSum(metricsState.bytesReceived, data.count)
            }
            return data
        }
    }

    @discardableResult
    package func resetReceiveContinuity(maxByteCount: Int, drainLimit: Int) throws -> Int {
        try withOpenSocketLock {
            receiveWindowByStream.removeAll(keepingCapacity: true)
            receiveStreamOrder.removeAll(keepingCapacity: true)
            jitterState = UdpMediaJitterState()

            guard drainLimit > 0 else {
                return 0
            }
            var drained = 0
            while drained < drainLimit,
                  try receiveDatagramIfAvailable(
                      socket: descriptor,
                      byteCount: maxByteCount,
                      buffer: &receiveScratch,
                      includingEmptyDatagrams: true
                  ) != nil {
                drained += 1
            }
            return drained
        }
    }

    private func decodeReceived(_ data: Data, receivedAt: UInt64) throws -> UdpMediaDecodedPacket {
        let decodeStart = DispatchTime.now().uptimeNanoseconds
        let decoded: UdpMediaDecodedPacket
        do {
            decoded = try UdpMediaPacket.decodeWithNestedPayload(data)
        } catch {
            recordMalformedReceived()
            throw UdpMediaMalformedDatagramError(reason: String(describing: error))
        }
        recordReceived(
            decoded,
            byteCount: data.count,
            receivedAt: receivedAt,
            depacketizationDurationMicroseconds: mediaTransportElapsedMicroseconds(since: decodeStart)
        )
        return decoded
    }

    func recordReceived(
        _ decoded: UdpMediaDecodedPacket,
        byteCount: Int,
        receivedAt: UInt64,
        depacketizationDurationMicroseconds: Double
    ) {
        let header = decoded.packet.header
        let fragment = UdpMediaFragmentPosition(decoded.decodedPayload)
        stateLock.lock()
        defer { stateLock.unlock() }
        depacketizationWindow.record(depacketizationDurationMicroseconds)
        metricsState.packetsReceived = saturatingOpenLolaCounterSum(metricsState.packetsReceived, 1)
        metricsState.bytesReceived = saturatingOpenLolaCounterSum(metricsState.bytesReceived, byteCount)
        let key = UdpMediaSequenceKey(payloadType: header.payloadType, streamID: header.streamID)
        let counts = receiveWindow(for: key).record(sequence: header.sequenceNumber, fragment: fragment)
        metricsState.packetsLost = saturatingOpenLolaCounterSum(metricsState.packetsLost, counts.lost)
        metricsState.latePackets = saturatingOpenLolaCounterSum(metricsState.latePackets, counts.late)
        metricsState.reorderedPackets = saturatingOpenLolaCounterSum(metricsState.reorderedPackets, counts.reordered)
        metricsState.duplicatePackets = saturatingOpenLolaCounterSum(metricsState.duplicatePackets, counts.duplicate)

        // Fragments of one sequence share a timestamp; their pacing is not network jitter.
        guard counts.isFirstOfSequence || fragment.count == 1 else {
            return
        }
        metricsState.jitterMicroseconds = jitterState.record(
            payloadType: header.payloadType,
            streamID: header.streamID,
            senderNanoseconds: header.timestampNanoseconds,
            arrivalNanoseconds: receivedAt
        )
    }

    /// Call when receiving ends: fragments still missing from earlier sequences are counted as lost.
    package func closeOpenReceiveSequences() {
        stateLock.lock()
        defer { stateLock.unlock() }
        for window in receiveWindowByStream.values {
            metricsState.packetsLost = saturatingOpenLolaCounterSum(metricsState.packetsLost, window.closeOpenSequences())
        }
    }

    /// Adds loss found by a protocol that reads raw datagrams and tracks its own sequence numbers.
    package func recordLostPackets(_ count: Int) {
        stateLock.lock()
        defer { stateLock.unlock() }
        metricsState.packetsLost = saturatingOpenLolaCounterSum(metricsState.packetsLost, max(0, count))
    }

    // Caller holds `stateLock`; counts the UDP payload bytes of one sent datagram.
    private func recordSent(byteCount: Int) {
        metricsState.packetsSent = saturatingOpenLolaCounterSum(metricsState.packetsSent, 1)
        metricsState.bytesSent = saturatingOpenLolaCounterSum(metricsState.bytesSent, byteCount)
    }

    private func recordMalformedReceived() {
        stateLock.lock()
        metricsState.malformedPackets = saturatingOpenLolaCounterSum(metricsState.malformedPackets, 1)
        stateLock.unlock()
    }

    /// Counters only. Prefer this for periodic reads: `metrics` also sorts both duration windows while holding the lock.
    public var counters: UdpMediaMetrics {
        stateLock.lock()
        defer { stateLock.unlock() }
        return metricsState
    }

    /// Oversize datagrams dropped in one receive call before it gives up, so a flood cannot pin the caller.
    static let maximumOversizeSkipsPerReceive = 64

    private func recordOversizeReceived() {
        stateLock.lock()
        metricsState.oversizeDatagrams = saturatingOpenLolaCounterSum(metricsState.oversizeDatagrams ?? 0, 1)
        stateLock.unlock()
    }

    // Caller holds `stateLock`.
    private func receiveWindow(for key: UdpMediaSequenceKey) -> UdpMediaStreamReceiveWindow {
        if let window = receiveWindowByStream[key] {
            return window
        }
        while receiveWindowByStream.count >= Self.maximumTrackedReceiveStreams,
              let evicted = receiveStreamOrder.first {
            receiveStreamOrder.removeFirst()
            receiveWindowByStream.removeValue(forKey: evicted)
            jitterState.remove(evicted)
        }
        receiveStreamOrder.append(key)
        let window = UdpMediaStreamReceiveWindow()
        receiveWindowByStream[key] = window
        return window
    }
}

private func validateDscp(_ value: Int) throws {
    guard (0...63).contains(value) else {
        throw UdpPcmRouteProbeError.invalidDscp(value)
    }
}

package func saturatingOpenLolaCounterSum(_ lhs: Int, _ rhs: Int) -> Int {
    let result = lhs.addingReportingOverflow(rhs)
    guard result.overflow else {
        return result.partialValue
    }
    return rhs >= 0 ? Int.max : Int.min
}

private func mediaTransportElapsedMicroseconds(since startNanoseconds: UInt64) -> Double {
    let end = DispatchTime.now().uptimeNanoseconds
    return Double(end >= startNanoseconds ? end - startNanoseconds : 0) / 1_000
}

struct UdpMediaSequenceKey: Hashable {
    var payloadType: SessionPayloadType
    var streamID: UInt32
}
