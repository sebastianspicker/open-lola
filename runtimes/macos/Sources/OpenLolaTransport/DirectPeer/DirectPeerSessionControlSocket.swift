import OpenLolaEvidenceModels
import OpenLolaSessionDomain
import OpenLolaContracts
// Coordinates direct-peer session execution and its result lifecycle, keeping runtime side effects separate from protocol values and validation policy.
import Darwin
import Dispatch
import Foundation

private let directPeerControlDatagramByteCount = 65_535
/// The largest UDP payload IPv4 carries.
private let directPeerControlMaximumSendByteCount = 65_507
private let directPeerControlPollDatagramLimit = 64

package final class DirectPeerSessionControlSocket: @unchecked Sendable {
    package let endpoint: SessionNetworkEndpoint
    package let readinessDescriptor: Int32
    private var descriptor: Int32 { readinessDescriptor }
    /// The longest one awaited control message may take.
    package let receiveTimeoutNanoseconds: UInt64
    private let stateLock = NSLock()
    /// Serialises use of `pollScratch` so the non-blocking poll reuses one receive buffer.
    private let pollLock = NSLock()
    private var pollScratch = [UInt8](repeating: 0, count: directPeerControlDatagramByteCount)
    private var sentDatagramsStorage = 0
    private var receivedDatagramsStorage = 0
    private var droppedDatagramsStorage = 0
    private var isClosed = false

    package var sentDatagrams: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return sentDatagramsStorage
    }

    package var receivedDatagrams: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return receivedDatagramsStorage
    }

    /// Control datagrams from the expected peer that failed to decode during non-blocking polls.
    package var droppedDatagrams: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return droppedDatagramsStorage
    }

    private init(
        endpoint: SessionNetworkEndpoint,
        descriptor: Int32,
        receiveTimeoutSeconds: Int
    ) {
        precondition(
            (1...directPeerMaximumTimeoutSeconds).contains(receiveTimeoutSeconds),
            "direct peer control receive timeout must be bounded"
        )
        self.endpoint = endpoint
        readinessDescriptor = descriptor
        receiveTimeoutNanoseconds = UInt64(receiveTimeoutSeconds) * 1_000_000_000
    }

    deinit {
        close()
    }

    package static func bindLoopback() throws -> DirectPeerSessionControlSocket {
        let descriptor = try makeUdpSocket(receiveTimeoutSeconds: 1)
        var succeeded = false
        defer {
            if !succeeded {
                closeUdpSocket(descriptor)
            }
        }
        try requestControlSendBuffer(descriptor)
        try OpenLolaTransport.bindLoopback(descriptor, port: 0)
        try setNonBlocking(descriptor)
        let socket = DirectPeerSessionControlSocket(
            endpoint: SessionNetworkEndpoint(
                host: "127.0.0.1",
                port: UInt16(bigEndian: try boundPort(descriptor))
            ),
            descriptor: descriptor,
            receiveTimeoutSeconds: 2
        )
        succeeded = true
        return socket
    }

    package static func bindIPv4(
        host: String,
        port: UInt16,
        receiveTimeoutSeconds: Int
    ) throws -> DirectPeerSessionControlSocket {
        guard (1...directPeerMaximumTimeoutSeconds).contains(receiveTimeoutSeconds) else {
            throw DirectPeerSessionSocketRunnerError.invalidTimeoutSeconds(receiveTimeoutSeconds)
        }
        let descriptor = try makeUdpSocket(receiveTimeoutSeconds: receiveTimeoutSeconds)
        var succeeded = false
        defer {
            if !succeeded {
                closeUdpSocket(descriptor)
            }
        }
        try requestControlSendBuffer(descriptor)
        try OpenLolaTransport.bindIPv4(descriptor, host: host, port: port.bigEndian)
        try setNonBlocking(descriptor)
        let socket = DirectPeerSessionControlSocket(
            endpoint: SessionNetworkEndpoint(
                host: host,
                port: UInt16(bigEndian: try boundPort(descriptor))
            ),
            descriptor: descriptor,
            receiveTimeoutSeconds: receiveTimeoutSeconds
        )
        succeeded = true
        return socket
    }

    package func send(_ message: SessionControlMessage, to endpoint: SessionNetworkEndpoint) throws {
        try send(datagram: try Self.datagram(for: message), to: endpoint)
    }

    /// The bytes of one message, refused when they do not fit into one datagram.
    package static func datagram(for message: SessionControlMessage) throws -> Data {
        let data = try SessionControlCodec.encode(message)
        guard data.count <= directPeerControlMaximumSendByteCount else {
            throw DirectPeerSessionSocketRunnerError.controlMessageTooLarge(
                byteCount: data.count,
                maximum: directPeerControlMaximumSendByteCount
            )
        }
        return data
    }

    package func send(datagram data: Data, to endpoint: SessionNetworkEndpoint) throws {
        try sendDatagram(
            data,
            socket: descriptor,
            host: endpoint.host,
            port: endpoint.port.bigEndian
        )
        incrementSentDatagrams()
    }

    /// Sends one datagram and tells whether the system took it; only a broken socket throws.
    package func offer(datagram data: Data, to endpoint: SessionNetworkEndpoint) throws -> UdpDatagramSendResult {
        let result = try trySendDatagram(
            data, socket: descriptor, host: endpoint.host, port: endpoint.port.bigEndian, nonBlocking: true
        )
        if result == .sent {
            incrementSentDatagrams()
        }
        return result
    }

    /// Counts a message that was read but does not belong to this session or step.
    package func noteUnusedMessage() {
        incrementDroppedDatagrams()
    }

    package func receiveMessages(
        count: Int,
        label: String,
        expectedSource: SessionNetworkEndpoint
    ) throws -> [SessionControlMessage] {
        var messages: [SessionControlMessage] = []
        messages.reserveCapacity(count)
        for index in 0..<count {
            messages.append(try receiveMessage(
                label: "\(label)-\(index + 1)",
                expectedSource: expectedSource
            ))
        }
        return messages
    }

    package func receiveMessage(
        label: String,
        expectedSource: SessionNetworkEndpoint
    ) throws -> SessionControlMessage {
        let deadline = DispatchTime.now().uptimeNanoseconds + receiveTimeoutNanoseconds
        while DispatchTime.now().uptimeNanoseconds < deadline {
            if let message = try receiveMessageIfAvailable(expectedSource: expectedSource) {
                return message
            }
            try waitForDatagram(until: deadline)
        }
        throw DirectPeerSessionSocketRunnerError.timedOutWaitingForControlMessage(
            "\(label) (dropped datagrams: \(droppedDatagrams))"
        )
    }

    /// Polls at most `directPeerControlPollDatagramLimit` datagrams without blocking. Foreign-source
    /// datagrams are skipped and undecodable ones are counted as dropped instead of failing the caller.
    package func receiveMessageIfAvailable(
        expectedSource: SessionNetworkEndpoint
    ) throws -> SessionControlMessage? {
        try pollDatagrams(expectedSource: expectedSource) { decode($0) }
    }

    /// Like `receiveMessageIfAvailable`, but hands out the bytes, so that a repeat can be told apart undecoded.
    package func receiveDatagramIfAvailable(expectedSource: SessionNetworkEndpoint) throws -> Data? {
        try pollDatagrams(expectedSource: expectedSource) { $0 }
    }

    /// Decodes received bytes; bytes that are no control message count as dropped.
    package func decode(_ data: Data) -> SessionControlMessage? {
        do {
            return try SessionControlCodec.decode(data)
        } catch {
            incrementDroppedDatagrams()
            return nil
        }
    }

    /// Waits at most one millisecond for the next datagram, and not beyond `deadline`.
    package func waitForDatagram(until deadline: UInt64) throws {
        let now = DispatchTime.now().uptimeNanoseconds
        guard deadline > now else {
            return
        }
        try waitForReadableSocket(
            socket: descriptor,
            timeoutMicroseconds: min(1_000, max(1, (deadline - now) / 1_000))
        )
    }

    private func pollDatagrams<Value>(
        expectedSource: SessionNetworkEndpoint,
        _ value: (Data) -> Value?
    ) throws -> Value? {
        pollLock.lock()
        defer { pollLock.unlock() }
        for _ in 0..<directPeerControlPollDatagramLimit {
            guard let datagram = try receiveDatagramWithSourceIfAvailable(
                socket: descriptor,
                byteCount: directPeerControlDatagramByteCount,
                buffer: &pollScratch
            ) else {
                return nil
            }
            guard controlSourceMatches(datagram, expectedSource: expectedSource) else {
                continue
            }
            incrementReceivedDatagrams()
            guard !datagram.isTruncated else {
                incrementDroppedDatagrams()
                continue
            }
            if let value = value(datagram.data) {
                return value
            }
        }
        return nil
    }

    package func close() {
        guard markClosed() else {
            return
        }
        closeUdpSocket(descriptor)
    }

    private func incrementSentDatagrams() {
        stateLock.lock()
        sentDatagramsStorage += 1
        stateLock.unlock()
    }

    private func incrementReceivedDatagrams() {
        stateLock.lock()
        receivedDatagramsStorage += 1
        stateLock.unlock()
    }

    private func incrementDroppedDatagrams() {
        stateLock.lock()
        droppedDatagramsStorage += 1
        stateLock.unlock()
    }

    private func markClosed() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isClosed else {
            return false
        }
        isClosed = true
        return true
    }
}

/// macOS refuses a datagram longer than the send buffer, so the buffer has to hold the largest message.
private func requestControlSendBuffer(_ descriptor: Int32) throws {
    var byteCount = Int32(directPeerControlDatagramByteCount)
    let result = setsockopt(descriptor, SOL_SOCKET, SO_SNDBUF, &byteCount, socklen_t(MemoryLayout<Int32>.size))
    if result != 0 {
        throw UdpPcmRouteProbeError.setSocketOptionFailed(errno)
    }
}

private func controlSourceMatches(
    _ datagram: UdpDatagramWithSource,
    expectedSource: SessionNetworkEndpoint
) -> Bool {
    datagram.host == expectedSource.host && datagram.port == expectedSource.port
}
